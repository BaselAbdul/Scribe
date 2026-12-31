import Foundation

/// Rolling window of recent 16 kHz mono audio, addressable by media time.
///
/// Exists because of the ordering the design demands: text is streamed from
/// Apple the instant it arrives, and only *then* is the utterance's audio
/// handed to whisper for a native-script second opinion. By that point the
/// audio has already gone past, so a slice of it has to be recoverable after
/// the fact.
///
/// The window is bounded rather than unbounded: at 16 kHz mono Float32 this is
/// 64 kB per second, so 180 seconds costs about 11.5 MB. Keeping a whole
/// unlimited-length meeting in memory would defeat the point of streaming it
/// to disk in the first place.
final class AudioHistory {

    private var samples: [Float]
    private let capacity: Int
    /// Media time of `samples[0]`. Advances as the window slides.
    private var baseMediaTime: TimeInterval = 0

    init(seconds: TimeInterval = 180) {
        capacity = Int(seconds * TranscriptionAudioFormat.sampleRate)
        samples = []
        samples.reserveCapacity(capacity)
    }

    var earliestMediaTime: TimeInterval { baseMediaTime }

    var latestMediaTime: TimeInterval {
        baseMediaTime + Double(samples.count) / TranscriptionAudioFormat.sampleRate
    }

    var sampleCount: Int { samples.count }

    func append(_ chunk: [Float], startMediaTime: TimeInterval) {
        if samples.isEmpty { baseMediaTime = startMediaTime }
        samples.append(contentsOf: chunk)
        if samples.count > capacity {
            let excess = samples.count - capacity
            samples.removeFirst(excess)
            baseMediaTime += Double(excess) / TranscriptionAudioFormat.sampleRate
        }
    }

    /// Samples covering `range`, or `nil` if the window no longer holds them.
    ///
    /// `padding` widens the slice on both sides. Whisper's accuracy falls off
    /// sharply when an utterance is cut flush against its first and last
    /// phoneme, and the recogniser's own boundaries are tight, so a little
    /// context on each side is worth the extra samples.
    func slice(from start: TimeInterval,
               to end: TimeInterval,
               padding: TimeInterval = 0.25) -> (samples: [Float], startMediaTime: TimeInterval)? {
        guard end > start else { return nil }
        let paddedStart = max(baseMediaTime, start - padding)
        let paddedEnd = min(latestMediaTime, end + padding)
        guard paddedEnd > paddedStart else { return nil }

        let rate = TranscriptionAudioFormat.sampleRate
        let startIndex = Int((paddedStart - baseMediaTime) * rate)
        let endIndex = Int((paddedEnd - baseMediaTime) * rate)
        guard startIndex >= 0, endIndex <= samples.count, endIndex > startIndex else { return nil }
        return (Array(samples[startIndex..<endIndex]), paddedStart)
    }

    func reset() {
        samples.removeAll(keepingCapacity: true)
        baseMediaTime = 0
    }
}
