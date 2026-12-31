import AVFoundation
import Foundation

/// Writes sound to disk as it is heard, in parts.
///
/// Called on the audio thread, so everything is behind one lock and nothing here waits
/// for anything but the disk.
final class PartWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let format: AVAudioFormat
    private let place: (Int) -> URL
    private let finished: (URL, Int, TimeInterval, TimeInterval) -> Void
    private var file: AVAudioFile?
    private var index = 0
    private var frames: AVAudioFrameCount = 0
    private var before: TimeInterval = 0
    private var made = 0
    private var isClosed = false
    private var loudness: Float = 0
    private var heard = false
    private var failed = false

    private let partLength: TimeInterval

    /// - Parameter old: what it carries on from, closed. Given here and not afterwards,
    ///   because the first sound can come before the next line runs, and would be
    ///   written over the beginning of the recording.
    init(format: AVAudioFormat, partLength: TimeInterval = ListenSound.partLength, after old: PartWriter? = nil, place: @escaping (Int) -> URL, finished: @escaping (URL, Int, TimeInterval, TimeInterval) -> Void) {
        self.format = format
        self.partLength = partLength
        if let old { (index, before) = old.lock.withLock { (old.index, old.before) } }
        self.place = place
        self.finished = finished
    }

    var level: Float { lock.withLock { loudness } }
    var hasSound: Bool { lock.withLock { heard } }
    var hasFailed: Bool { lock.withLock { failed } }
    /// How much has been written, which is the truth about how long it is.
    var seconds: TimeInterval { lock.withLock { before + Double(frames) / format.sampleRate } }

    func write(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        var sum: Float = 0
        if let samples = buffer.floatChannelData?[0] {
            for i in stride(from: 0, to: Int(buffer.frameLength), by: 4) { sum += samples[i] * samples[i] }
        }
        lock.withLock {
            guard !isClosed else { return }
            // A voice in a room is quiet, so it is lifted to where it can be seen.
            loudness = max(min(1, (sum / Float(buffer.frameLength / 4 + 1)).squareRoot() * 9), loudness * 0.8)
            do {
                if file == nil { file = try AVAudioFile(forWriting: place(index), settings: ListenSound.settings(sampleRate: format.sampleRate), commonFormat: format.commonFormat, interleaved: format.isInterleaved) }
                try file?.write(from: mono(buffer))
                frames += buffer.frameLength
                heard = true
                if Double(frames) / format.sampleRate >= partLength { cut() }
            } catch { failed = true }
        }
    }

    private func mono(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard let wanted = file?.processingFormat, buffer.format.channelCount != wanted.channelCount,
              let one = AVAudioPCMBuffer(pcmFormat: wanted, frameCapacity: buffer.frameLength), let from = buffer.floatChannelData, let to = one.floatChannelData else { return buffer }
        one.frameLength = buffer.frameLength
        to[0].update(from: from[0], count: Int(buffer.frameLength))
        return one
    }

    private func cut() {
        guard file != nil, frames > 0 else { file = nil; return }
        file = nil      // closes it
        let seconds = Double(frames) / format.sampleRate
        finished(place(index), index, before, seconds)
        before += seconds
        frames = 0
        index += 1
        made += 1
    }

    /// - Returns: how many parts there are altogether.
    func close() -> Int {
        lock.withLock {
            if !isClosed { cut(); isClosed = true }
            return index
        }
    }
}

/// Puts a recording's parts back together, each exactly where it belongs.
enum ListenJoin {
    /// What an AAC encoder puts in front of the first sound. An `.aac` file has nowhere
    /// to say so, and left in, every part would push the rest later.
    private static let lead: AVAudioFramePosition = 2_112

    struct Made: Equatable, Sendable {
        /// How long the file is.
        var duration: TimeInterval
        var sampleRate: Double
        /// Parts that could not be read, or not to their end. What they held is not in
        /// the file, so whoever puts the parts away must keep these.
        var unread: [ListenPart]
    }

    /// - Parameter duration: how long the recording was, which is longer than its parts
    ///   when some are missing.
    static func join(_ parts: [(part: ListenPart, url: URL)], duration: TimeInterval, into output: URL) throws -> Made {
        let parts = parts.sorted { $0.part.index < $1.part.index }
        // The best there is, so that a few minutes through a headset do not make the
        // rest of the meeting worse.
        let rate = parts.compactMap { try? AVAudioFile(forReading: $0.url).processingFormat.sampleRate }.max() ?? 0
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { throw CocoaError(.fileReadCorruptFile) }
        try? FileManager.default.removeItem(at: output)
        var written: AVAudioFramePosition = 0, unread: [ListenPart] = []
        do {
            let file = try AVAudioFile(forWriting: output, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: rate >= 32_000 ? 64_000 : 32_000],
                                       commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else { throw CocoaError(.featureUnsupported) }

            func silence(until position: AVAudioFramePosition) throws {
                while written < position {
                    buffer.frameLength = AVAudioFrameCount(min(16_384, position - written))
                    if let samples = buffer.floatChannelData { samples[0].update(repeating: 0, count: Int(buffer.frameLength)) }
                    try file.write(from: buffer)
                    written += AVAudioFramePosition(buffer.frameLength)
                }
            }

            for (part, url) in parts {
                guard let source = try? AVAudioFile(forReading: url), source.length > lead else { unread.append(part); continue }
                let start = AVAudioFramePosition((part.start * rate).rounded()), wanted = AVAudioFramePosition((part.duration * rate).rounded())
                try silence(until: start)
                source.framePosition = lead
                let from = source.processingFormat, own = AVAudioFramePosition((part.duration * from.sampleRate).rounded())
                guard let converter = AVAudioConverter(from: from, to: format), let piece = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 8_192) else { unread.append(part); continue }
                nonisolated(unsafe) var left = own
                var put: AVAudioFramePosition = 0, isOver = false
                while !isOver, put < wanted {
                    buffer.frameLength = 0
                    let status = converter.convert(to: buffer, error: nil) { _, state in
                        guard left > 0, source.framePosition < source.length,
                              (try? source.read(into: piece, frameCount: AVAudioFrameCount(min(8_192, left)))) != nil, piece.frameLength > 0 else { state.pointee = .endOfStream; return nil }
                        left -= AVAudioFramePosition(piece.frameLength)
                        state.pointee = .haveData
                        return piece
                    }
                    isOver = status != .haveData
                    buffer.frameLength = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameLength), wanted - put))
                    if buffer.frameLength > 0 { try file.write(from: buffer) }
                    put += AVAudioFramePosition(buffer.frameLength)
                    written += AVAudioFramePosition(buffer.frameLength)
                }
                if Double(left) / from.sampleRate > 0.5 { unread.append(part) }
            }
            try silence(until: AVAudioFramePosition((duration * rate).rounded()))
        }
        guard written > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return Made(duration: Double(written) / rate, sampleRate: rate, unread: unread)
    }
}
