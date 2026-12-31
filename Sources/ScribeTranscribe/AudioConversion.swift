import AVFoundation
import Foundation
import os

/// Bridges the capture layer's realtime callbacks to the transcription
/// pipeline's 16 kHz mono stream.
///
/// Capture runs at 48 kHz Float32 **interleaved** — the system-audio tap
/// reports `flags=9`, so both channels arrive in one buffer rather than one
/// buffer per channel, and de-interleaving is required rather than optional.
/// Both engines want 16 kHz mono, so exactly one conversion sits here and its
/// output is shared.
///
/// Split into two halves on purpose. `append` runs on a realtime audio thread
/// and does nothing but downmix into a preallocated ring: no allocation, no
/// locks held across work, no `AVAudioConverter`. `drain` runs on a normal
/// task and does the resampling, where a few milliseconds of jitter cost
/// nothing.
public final class TranscriptionAudioFeed: @unchecked Sendable {

    private let log = Logger(subsystem: "com.scribe.app", category: "AudioFeed")

    /// Capacity in 48 kHz frames.
    ///
    /// Sized for engine startup, not for the steady state. The drain loop only
    /// begins once `SpeechAnalyzer` has checked its assets and prepared, and
    /// once whisper has mapped a 574 MB model — measured at over eight
    /// seconds, during which an eight-second ring overflowed and dropped the
    /// opening 0.6 s of the recording. Thirty seconds of 48 kHz mono Float32
    /// is 5.8 MB, which is a cheap way to guarantee the first words of a
    /// meeting are transcribed.
    private let capacity: Int
    private var storage: [Float]
    private var writeIndex = 0
    private var readIndex = 0
    private var filled = 0
    private let lock = OSAllocatedUnfairLock()
    private var enabled = false
    private var droppedFrames = 0

    /// Scratch space for the interleaved-to-mono downmix, sized once so the
    /// realtime path never allocates.
    private var monoScratch: [Float]

    private let inputSampleRate: Double
    private let converter: AVAudioConverter
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat

    /// Total 16 kHz samples emitted, which *is* the media-time cursor: writes
    /// are gated while paused, so emitted samples divided by 16 000 equals
    /// recorded seconds and stays aligned with the recording timeline.
    private var emittedSamples: Int = 0

    public init(inputSampleRate: Double = 48_000, capacitySeconds: Double = 30) throws {
        self.inputSampleRate = inputSampleRate
        self.capacity = Int(inputSampleRate * capacitySeconds)
        self.storage = [Float](repeating: 0, count: capacity)
        self.monoScratch = [Float](repeating: 0, count: 65_536)

        guard let input = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                        sampleRate: inputSampleRate,
                                        channels: 1,
                                        interleaved: false) else {
            throw TranscriptionError.audioConversionFailed("cannot describe the \(Int(inputSampleRate)) Hz input format")
        }
        self.inputFormat = input
        self.outputFormat = TranscriptionAudioFormat.float32Mono
        guard let converter = AVAudioConverter(from: input, to: outputFormat) else {
            throw TranscriptionError.audioConversionFailed("no converter from \(Int(inputSampleRate)) Hz to 16 kHz mono")
        }
        // Anti-aliasing matters here: 48 kHz to 16 kHz is 3:1 decimation, and
        // naive sample-dropping would fold everything above 8 kHz back into
        // the speech band as noise the recogniser then has to fight.
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        self.converter = converter
    }

    /// Opens and closes the gate. Mirrors the recorder's pause behaviour so
    /// the transcript's media timeline matches the audio file's.
    public func setEnabled(_ on: Bool) {
        lock.withLockUnchecked { enabled = on }
    }

    public var isEnabled: Bool { lock.withLockUnchecked { enabled } }

    /// Frames discarded because the consumer fell behind. Non-zero means the
    /// transcript has a hole in it, which the UI is entitled to say.
    public var droppedFrameCount: Int { lock.withLockUnchecked { droppedFrames } }

    /// Realtime-safe. `samples` is interleaved with `channels` channels.
    public func append(_ samples: UnsafePointer<Float>, frames: Int, channels: Int) {
        guard frames > 0, channels > 0 else { return }
        lock.withLockUnchecked {
            guard enabled else { return }

            // Downmix in place into the scratch buffer. Averaging rather than
            // summing keeps a stereo tap from clipping when both channels
            // carry the same signal, which is the normal case for a system
            // audio tap of a mono voice call.
            let n = min(frames, monoScratch.count)
            if channels == 1 {
                monoScratch.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress!.update(from: samples, count: n)
                }
            } else {
                let scale = 1.0 / Float(channels)
                monoScratch.withUnsafeMutableBufferPointer { dst in
                    for frame in 0..<n {
                        var sum: Float = 0
                        let base = frame * channels
                        for channel in 0..<channels { sum += samples[base + channel] }
                        dst[frame] = sum * scale
                    }
                }
            }

            for i in 0..<n {
                storage[writeIndex] = monoScratch[i]
                writeIndex = (writeIndex + 1) % capacity
                if filled == capacity {
                    readIndex = (readIndex + 1) % capacity
                    droppedFrames += 1
                } else {
                    filled += 1
                }
            }
        }
    }

    /// One chunk of converted audio, with the media time of its first sample.
    public struct Chunk: Sendable {
        /// 16 kHz mono Float32.
        public let samples: [Float]
        public let startMediaTime: TimeInterval
        public var duration: TimeInterval {
            Double(samples.count) / TranscriptionAudioFormat.sampleRate
        }
    }

    /// Converted samples not yet handed out, because they do not fill a whole
    /// block.
    private var outputCarry: [Float] = []
    private var carryStartMediaTime: TimeInterval = 0

    /// A second, independent view of the same converted audio for the language
    /// identifier.
    ///
    /// Separate because the block quantisation above is a `SpeechDetector`
    /// requirement, not a property of the audio, and imposing it on language ID
    /// would put up to half a second of pure queueing delay in front of a
    /// decision the model itself makes in 33 ms — a third of the entire latency
    /// budget spent waiting for a buffer to fill. This path hands over whatever
    /// has been converted, so its granularity is the drain loop's 100 ms tick.
    private var languageIDCarry: [Float] = []
    private var languageIDCarryStartMediaTime: TimeInterval = 0

    /// Analyzer inputs are emitted in exact multiples of this many 16 kHz
    /// samples — half a second.
    ///
    /// `SpeechDetector`, running as a second module on the same analyzer, is
    /// strict about input geometry in a way the transcriber alone is not.
    /// Feeding it whatever had accumulated since the last 100 ms tick — which
    /// varies between roughly 0.08 s and 0.17 s depending on when the capture
    /// callbacks landed — made it fail with "Audio input timestamp overlaps or
    /// precedes prior audio input", which tore down the whole result stream
    /// mid-recording and silently ended transcription. The earlier spike and
    /// the headless probe both happened to feed exact fixed-size slices, which
    /// is why neither ever saw this.
    public static let outputBlockSize = Int(sampleRateBlock)
    private static let sampleRateBlock = TranscriptionAudioFormat.sampleRate * 0.5

    /// Converts and returns whole blocks only. Returns `nil` when less than a
    /// block has accumulated, so callers can poll cheaply.
    public func drain() -> Chunk? {
        accumulate()
        let blocks = outputCarry.count / Self.outputBlockSize
        guard blocks > 0 else { return nil }
        let count = blocks * Self.outputBlockSize
        let samples = Array(outputCarry[0..<count])
        let startMediaTime = carryStartMediaTime
        outputCarry.removeFirst(count)
        carryStartMediaTime += Double(count) / TranscriptionAudioFormat.sampleRate
        return Chunk(samples: samples, startMediaTime: startMediaTime)
    }

    /// Converted audio for the language identifier, at whatever granularity has
    /// accumulated. Independent of `drain`: calling either does not consume the
    /// other's backlog.
    public func drainForLanguageID() -> Chunk? {
        accumulate()
        guard !languageIDCarry.isEmpty else { return nil }
        let samples = languageIDCarry
        let startMediaTime = languageIDCarryStartMediaTime
        languageIDCarry.removeAll(keepingCapacity: true)
        languageIDCarryStartMediaTime += Double(samples.count) / TranscriptionAudioFormat.sampleRate
        return Chunk(samples: samples, startMediaTime: startMediaTime)
    }

    /// Everything left over, including a partial block.
    ///
    /// Only for the end of a recording: the last fraction of a second of a
    /// meeting is worth transcribing even though it does not fill a block, and
    /// by then there is no following input for it to conflict with.
    public func drainRemainder() -> Chunk? {
        accumulate()
        guard !outputCarry.isEmpty else { return nil }
        let samples = outputCarry
        let startMediaTime = carryStartMediaTime
        outputCarry.removeAll(keepingCapacity: true)
        carryStartMediaTime += Double(samples.count) / TranscriptionAudioFormat.sampleRate
        return Chunk(samples: samples, startMediaTime: startMediaTime)
    }

    /// Moves whatever the capture callbacks have written into the converted
    /// carry buffer.
    private func accumulate() {
        var pending: [Float] = []
        lock.withLockUnchecked {
            guard filled > 0 else { return }
            pending = [Float](repeating: 0, count: filled)
            for i in 0..<filled {
                pending[i] = storage[readIndex]
                readIndex = (readIndex + 1) % capacity
            }
            filled = 0
        }
        guard !pending.isEmpty, let converted = convert(pending) else { return }
        emittedSamples += converted.count
        outputCarry.append(contentsOf: converted)

        languageIDCarry.append(contentsOf: converted)
        // Bounded, unlike `outputCarry`, because this side has a consumer that
        // may not exist. With no language-ID model installed nothing ever drains
        // it, and an unbounded buffer would then grow at 64 kB per second — 230 MB
        // over an hour-long meeting — to hold audio no one was going to read.
        // Dropping the oldest is also right when the consumer merely falls
        // behind: a language decision about a moment that has passed is worthless,
        // so the newest audio is the audio worth keeping.
        if languageIDCarry.count > Self.languageIDCarryLimit {
            let excess = languageIDCarry.count - Self.languageIDCarryLimit
            languageIDCarry.removeFirst(excess)
            languageIDCarryStartMediaTime += Double(excess) / TranscriptionAudioFormat.sampleRate
        }
    }

    /// Four seconds, comfortably more than the 1.5 s window the identifier asks
    /// for plus the 100 ms drain tick, and small enough to be free.
    private static let languageIDCarryLimit = Int(TranscriptionAudioFormat.sampleRate * 4)

    private func convert(_ input: [Float]) -> [Float]? {
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat,
                                              frameCapacity: AVAudioFrameCount(input.count)) else {
            return nil
        }
        inBuffer.frameLength = AVAudioFrameCount(input.count)
        guard let channel = inBuffer.floatChannelData?[0] else { return nil }
        input.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: input.count) }

        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        // The converter's internal filter delay can push the output a frame or
        // two past the naive ratio, so the extra headroom is not cosmetic.
        let capacity = AVAudioFrameCount(Double(input.count) * ratio) + 1024
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat,
                                               frameCapacity: capacity) else { return nil }

        // `AVAudioConverterInputBlock` is typed `@Sendable`, but the converter
        // pulls from it synchronously on this thread and does not retain it
        // past the call, so neither the flag nor the buffer actually escapes.
        // The compiler cannot see that contract, hence the explicit opt-out
        // rather than a lock that would only cost time.
        nonisolated(unsafe) let source = inBuffer
        nonisolated(unsafe) var supplied = false
        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return source
        }
        if let error {
            log.error("48k->16k conversion failed: \(error.localizedDescription)")
            return nil
        }
        guard outBuffer.frameLength > 0, let out = outBuffer.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: out, count: Int(outBuffer.frameLength)))
    }

    public func reset() {
        lock.withLockUnchecked {
            readIndex = 0
            writeIndex = 0
            filled = 0
            droppedFrames = 0
        }
        converter.reset()
        emittedSamples = 0
        outputCarry.removeAll(keepingCapacity: true)
        carryStartMediaTime = 0
        languageIDCarry.removeAll(keepingCapacity: true)
        languageIDCarryStartMediaTime = 0
    }
}

// MARK: - Buffer helpers

public enum AudioBufferBridge {

    /// Wraps 16 kHz mono Float32 samples as the Int16 interleaved buffer that
    /// `SpeechAnalyzer` asks for.
    ///
    /// `bestAvailableAudioFormat` reports Int16 interleaved for en_US and for
    /// every installed Indic locale, so this conversion is unavoidable rather
    /// than a preference.
    public static func int16Buffer(from samples: [Float],
                                   format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(samples.count)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)

        if format.commonFormat == .pcmFormatFloat32 {
            guard let channel = buffer.floatChannelData?[0] else { return nil }
            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
            return buffer
        }

        guard let channel = buffer.int16ChannelData?[0] else { return nil }
        for i in 0..<samples.count {
            // Clamp before scaling: a sample slightly over 1.0 from the mixer's
            // gain stage would otherwise wrap to full-scale negative and read
            // as a loud click to the recogniser.
            let clamped = max(-1, min(1, samples[i]))
            channel[i] = Int16(clamped * 32_767)
        }
        return buffer
    }

    /// Reads an audio file as 16 kHz mono Float32, for transcribing a session
    /// that was recorded earlier.
    public static func loadMonoSamples(from url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = TranscriptionAudioFormat.float32Mono
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target) else {
            throw TranscriptionError.audioConversionFailed(
                "no converter from \(file.processingFormat) to 16 kHz mono")
        }
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue

        let readChunk: AVAudioFrameCount = 32_768
        guard let inBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                              frameCapacity: readChunk) else {
            throw TranscriptionError.audioConversionFailed("cannot allocate a read buffer")
        }
        let ratio = target.sampleRate / file.processingFormat.sampleRate
        guard let outBuffer = AVAudioPCMBuffer(
            pcmFormat: target,
            frameCapacity: AVAudioFrameCount(Double(readChunk) * ratio) + 4096) else {
            throw TranscriptionError.audioConversionFailed("cannot allocate a conversion buffer")
        }

        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) * ratio) + 1024)
        var reachedEnd = false

        /// Carries a failure out of the converter's input block.
        ///
        /// The block can only answer "here is audio" or "the stream ended", so a
        /// read that fails half way through a file looks exactly like a file
        /// that simply stopped. Swallowing it returned a short buffer and no
        /// error, and the caller then transcribed a truncated recording — or an
        /// empty one — believing it had the whole thing.
        final class ReadFailure: @unchecked Sendable { var error: (any Error)? }
        let readFailure = ReadFailure()

        // Synchronous pull, as above: the block runs on this thread inside
        // `convert` and the read buffer is reused across iterations by design.
        nonisolated(unsafe) let source = inBuffer
        while !reachedEnd {
            var error: NSError?
            let status = converter.convert(to: outBuffer, error: &error) { _, inputStatus in
                do {
                    source.frameLength = 0
                    try file.read(into: source)
                    if source.frameLength == 0 {
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    inputStatus.pointee = .haveData
                    return source
                } catch {
                    readFailure.error = error
                    inputStatus.pointee = .endOfStream
                    return nil
                }
            }
            if let error {
                throw TranscriptionError.audioConversionFailed(error.localizedDescription)
            }
            if outBuffer.frameLength > 0, let channel = outBuffer.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel,
                                                               count: Int(outBuffer.frameLength)))
            }
            if status == .endOfStream || status == .error { reachedEnd = true }
            outBuffer.frameLength = 0
        }

        // How much of the file actually came back is the only question that
        // matters, and it is asked here rather than at the point of failure
        // because the two ways this ends look identical from inside the loop.
        //
        // Every concatenated AAC file this app writes throws on its final
        // read — measured at 2,297,754 of 2,299,200 samples, so 0.09 s short of
        // a 143.7 s recording. Treating that as fatal would refuse to
        // transcribe recordings that are entirely fine, which is how this check
        // was first written and immediately wrong.
        //
        // A read that fails in the *middle* is the case worth refusing, and it
        // is the one that was silently returning a truncated recording: the
        // caller got a short buffer, no error, and transcribed the fraction of
        // the meeting that happened to survive.
        let expected = Double(file.length) * ratio
        let missingSeconds = (expected - Double(samples.count)) / target.sampleRate
        if expected > 0, missingSeconds > 1 {
            let detail = readFailure.error.map { ": \($0.localizedDescription)" } ?? ""
            throw TranscriptionError.audioConversionFailed(
                String(format: "%@ decoded to %.1fs of its %.1fs, losing %.1fs%@",
                       url.lastPathComponent,
                       Double(samples.count) / target.sampleRate,
                       expected / target.sampleRate,
                       missingSeconds, detail))
        }
        if let failure = readFailure.error {
            Logger(subsystem: "com.scribe.app", category: "AudioConversion").info("""
                \(url.lastPathComponent, privacy: .public) threw on its last read but \
                decoded complete (\(String(format: "%.2f", missingSeconds), privacy: .public)s \
                short): \(failure.localizedDescription, privacy: .public)
                """)
        }
        return samples
    }
}
