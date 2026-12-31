import Foundation

/// Puts a saved track back on the recording's clock.
///
/// The tracks of one recording are not always the same length, for two reasons,
/// and anything that compares them has to undo both first.
///
/// **Muting cuts.** While the microphone is muted nothing is written, so what was
/// said afterwards sits earlier in the file than it did in the meeting. The gaps
/// are recorded, and on this user's library they explain the difference to the
/// second.
///
/// **A headset changes the speed.** When a Bluetooth headset switches to its call
/// mode the system's audio drops to 16 kHz, and recordings made before that was
/// noticed hold 16 kHz sound labelled 48 kHz. Such a track is a third of its
/// proper length and plays three times too fast. Every sample is there; only the
/// label is wrong.
public enum TrackTimeline {

    private static let deviceRates: [Double] = [8_000, 16_000, 24_000, 32_000, 44_100, 48_000, 96_000]
    private static let tolerance = 0.015

    /// The rate a track's samples were really captured at, judged by its length.
    ///
    /// - Parameter recordingSeconds: how long the track ought to be. For the
    ///   microphone that is the recording less its muted time.
    /// - Returns: `nil` when no single rate explains it, which is what a headset
    ///   that switched half way through looks like. Guessing there would put words
    ///   at the wrong moment.
    public static func trueRate(trackSeconds: TimeInterval,
                                recordingSeconds: TimeInterval,
                                labelled: Double) -> Double? {
        guard trackSeconds > 0, recordingSeconds > 0 else { return nil }
        let implied = labelled * trackSeconds / recordingSeconds
        // The label is tried first, so that a track that matches is never touched.
        return ([labelled] + deviceRates).first { abs(implied / $0 - 1) <= tolerance }
    }

    // MARK: Muted time

    /// A stretch that exists in the file, and when in the recording it happened.
    public struct Piece: Sendable, Equatable {
        public var media: TimeInterval
        public var file: TimeInterval
        public var length: TimeInterval

        public init(media: TimeInterval, file: TimeInterval, length: TimeInterval) {
            self.media = media
            self.file = file
            self.length = length
        }
    }

    /// Where in the file to find a stretch of the recording.
    public static func pieces(from start: TimeInterval, to end: TimeInterval,
                              gaps: [Session.MicrophoneGap]) -> [Piece] {
        var pieces: [Piece] = []
        var cursor = 0.0, cut = 0.0
        func take(until limit: TimeInterval) {
            let from = max(cursor, start), to = min(limit, end)
            if to > from { pieces.append(Piece(media: from, file: from - cut, length: to - from)) }
        }
        for gap in merged(gaps) {
            take(until: gap.lowerBound)
            cut += gap.upperBound - gap.lowerBound
            cursor = gap.upperBound
        }
        take(until: .infinity)
        return pieces
    }

    public static func mutedSeconds(_ gaps: [Session.MicrophoneGap], duration: TimeInterval) -> TimeInterval {
        merged(gaps).reduce(0) { $0 + max(0, min($1.upperBound, duration) - $1.lowerBound) }
    }

    /// A whole track with the silence put back.
    public static func rebuilt(_ samples: [Float], sampleRate: Double,
                               gaps: [Session.MicrophoneGap], duration: TimeInterval) -> [Float] {
        let total = Int((duration * sampleRate).rounded())
        var whole = [Float](repeating: 0, count: max(0, total))
        for piece in pieces(from: 0, to: duration, gaps: gaps) {
            let to = Int((piece.media * sampleRate).rounded())
            let from = Int((piece.file * sampleRate).rounded())
            let count = min(Int((piece.length * sampleRate).rounded()), total - to, samples.count - from)
            guard count > 0 else { continue }
            whole.replaceSubrange(to..<to + count, with: samples[from..<from + count])
        }
        return whole
    }

    /// Sorted, with overlaps joined. An open gap ran to the end.
    private static func merged(_ gaps: [Session.MicrophoneGap]) -> [ClosedRange<TimeInterval>] {
        var ranges: [ClosedRange<TimeInterval>] = []
        for gap in gaps.sorted(by: { $0.startMediaTime < $1.startMediaTime }) {
            let start = max(0, gap.startMediaTime), end = gap.endMediaTime ?? .infinity
            guard end > start else { continue }
            if let last = ranges.last, start <= last.upperBound {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, end)
            } else {
                ranges.append(start...end)
            }
        }
        return ranges
    }
}
