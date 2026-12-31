import AVFoundation
import Foundation
import os
import ScribeCore

/// Writes one audio stream to disk as a series of AAC segments, then stitches
/// them into a single file.
///
/// Segmenting exists for crash safety. An `.m4a` is only playable once its
/// container has been finalised on close, so a single multi-hour file that dies
/// with the process is unrecoverable. Rolling the file every few minutes bounds
/// the worst case to the final partial segment. On a clean stop the segments
/// are concatenated with a passthrough export, which re-muxes the existing AAC
/// frames rather than re-encoding, so stitching is lossless.
public final class SegmentedRecorder: @unchecked Sendable {

    /// What a finished stream turned out to be.
    public struct Output: Sendable {
        public let url: URL
        public let duration: TimeInterval
        public let sampleRate: Double
        public let channelCount: Int
        public let byteCount: Int64
        /// Number of segments that were concatenated. > 1 proves stitching ran.
        public let segmentCount: Int
        /// Set when stitching failed and the segments were left in place, so
        /// the user is told rather than silently handed a partial recording.
        public let stitchError: String?
    }

    private let log = Logger(subsystem: "com.scribe.app", category: "SegmentedRecorder")
    private let directory: URL
    private let source: AudioSource
    private let format: AVAudioFormat
    private let encoderSettings: [String: Any]
    private let segmentFrames: AVAudioFrameCount
    private let queue: DispatchQueue

    // Everything below is confined to `queue`.
    private var file: AVAudioFile?
    private var segmentIndex = 0
    private var framesInSegment: AVAudioFrameCount = 0
    private var segmentURLs: [URL] = []
    private var finished = false

    /// Published to the UI, which lives on another thread, so guarded.
    private let counters = OSAllocatedUnfairLock(initialState: Counters())
    private struct Counters {
        var totalFrames: AVAudioFramePosition = 0
        var byteCount: Int64 = 0
    }

    public var duration: TimeInterval {
        Double(counters.withLock { $0.totalFrames }) / format.sampleRate
    }

    public var byteCount: Int64 { counters.withLock { $0.byteCount } }

    public init(directory: URL,
                source: AudioSource,
                channels: Int,
                segmentSeconds: Double,
                bitRatePerChannel: Int = 64_000) throws {
        self.directory = directory
        self.source = source
        self.format = AudioFormats.float32(channels: AVAudioChannelCount(channels))
        self.encoderSettings = AudioFormats.aacSettings(channels: channels,
                                                        bitRatePerChannel: bitRatePerChannel)
        self.segmentFrames = AVAudioFrameCount(segmentSeconds * AudioFormats.sampleRate)
        self.queue = DispatchQueue(label: "com.scribe.recorder.\(source.rawValue)")
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        try queue.sync { try openNextSegment() }
    }

    private func segmentURL(_ index: Int) -> URL {
        directory.appendingPathComponent(String(format: "%@-%04d.m4a", source.rawValue, index))
    }

    private var combinedURL: URL {
        directory.appendingPathComponent("\(source.rawValue).m4a")
    }

    private func openNextSegment() throws {
        let url = segmentURL(segmentIndex)
        try? FileManager.default.removeItem(at: url)
        file = try AVAudioFile(forWriting: url,
                               settings: encoderSettings,
                               commonFormat: .pcmFormatFloat32,
                               interleaved: false)
        segmentURLs.append(url)
        framesInSegment = 0
        segmentIndex += 1
    }

    /// Appends interleaved Float32 frames. Safe to call from an audio callback:
    /// the samples are copied out before any queue hop.
    public func write(_ samples: UnsafePointer<Float>, frames: Int, channels: Int) {
        guard frames > 0, channels > 0 else { return }
        let copy = Array(UnsafeBufferPointer(start: samples, count: frames * channels))
        queue.async { [weak self] in
            self?.writeOnQueue(copy, frames: frames, channels: channels)
        }
    }

    private func writeOnQueue(_ samples: [Float], frames: Int, channels: Int) {
        guard !finished, let file else { return }
        let outChannels = Int(format.channelCount)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(frames)),
              let dst = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(frames)

        // De-interleave into the writer's planar layout, folding or spreading
        // channels when the source count does not match the track's.
        for ch in 0..<outChannels {
            let src = min(ch, channels - 1)
            let out = dst[ch]
            if channels == 1 {
                for f in 0..<frames { out[f] = samples[f] }
            } else {
                for f in 0..<frames { out[f] = samples[f * channels + src] }
            }
        }

        do {
            try file.write(from: buffer)
            counters.withLock { $0.totalFrames += AVAudioFramePosition(frames) }
            framesInSegment += AVAudioFrameCount(frames)
            if framesInSegment >= segmentFrames {
                // Releasing the file finalises the container, making the
                // segment independently playable.
                self.file = nil
                refreshByteCount()
                try openNextSegment()
            }
        } catch {
            log.error("write failed for \(self.source.rawValue): \(error.localizedDescription)")
        }
    }

    private func refreshByteCount() {
        let total = segmentURLs.reduce(Int64(0)) { $0 + Self.fileSize($1) }
        counters.withLock { $0.byteCount = total }
    }

    private static func fileSize(_ url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap(Int64.init) ?? 0
    }

    /// Finalises the current segment and concatenates everything into one file.
    public func finish(keepSegments: Bool = false) async -> Output? {
        let segments: [URL] = await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else { return continuation.resume(returning: []) }
                self.finished = true
                self.file = nil                       // finalise the last container
                self.refreshByteCount()
                // Segments below ~1 KB contain no audio, only container headers.
                let usable = self.segmentURLs.filter { Self.fileSize($0) > 1024 }
                continuation.resume(returning: usable)
            }
        }

        guard !segments.isEmpty else {
            log.error("no non-empty segments for \(self.source.rawValue)")
            return nil
        }

        let target = combinedURL
        try? FileManager.default.removeItem(at: target)

        if segments.count == 1 {
            // Nothing to stitch; just name it as the finished track.
            do {
                try FileManager.default.moveItem(at: segments[0], to: target)
            } catch {
                log.error("could not rename single segment: \(error.localizedDescription)")
                return output(url: segments[0], segmentCount: 1)
            }
            return output(url: target, segmentCount: 1)
        }

        let stitched = await concatenate(segments, into: target)
        guard case .success(let assembled) = stitched else {
            // Losing the stitch must not lose the audio.
            let reason: String
            if case .failure(let message) = stitched { reason = message } else { reason = "unknown" }
            log.error("concatenation failed: \(reason)")
            return output(url: segments[0], segmentCount: segments.count,
                          stitchError: reason)
        }

        if !keepSegments {
            for url in segments { try? FileManager.default.removeItem(at: url) }
        }
        return output(url: assembled, segmentCount: segments.count)
    }

    private func output(url: URL, segmentCount: Int, stitchError: String? = nil) -> Output {
        Output(url: url,
               duration: duration,
               sampleRate: format.sampleRate,
               channelCount: Int(format.channelCount),
               byteCount: Self.fileSize(url),
               segmentCount: segmentCount,
               stitchError: stitchError)
    }

    /// Stitches AAC segments into one `.m4a`, losslessly.
    ///
    /// The container-level work lives in `AudioConcatenator` so that crash
    /// recovery reassembles orphaned segments through exactly this code path
    /// rather than a second copy of it. See that type for the three approaches
    /// that were measured and rejected first.
    private func concatenate(_ segments: [URL], into output: URL) async -> StitchResult {
        let report = await AudioConcatenator.join(segments, into: output)
        switch report.result {
        case .success(let url): return .success(url)
        case .failure(let message): return .failure(message)
        }
    }

    private enum StitchResult {
        case success(URL)
        case failure(String)
    }
}
