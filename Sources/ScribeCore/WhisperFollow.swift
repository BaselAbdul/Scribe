import Foundation

/// How Whisper keeps up with a conversation while it is going on.
///
/// It stays a sentence or two behind, reads up to a real pause and never in the middle of
/// a sentence, and puts its lines where the quick preview was.
public enum WhisperFollow {
    private static let least: TimeInterval = 4, usual: TimeInterval = 8, most: TimeInterval = 20
    private static let pause: TimeInterval = 0.4, finished: TimeInterval = 1

    /// How much of what has been heard and not read should be read now, in seconds from
    /// its beginning. `nil` to wait.
    ///
    /// - Parameter loudness: decibels, one value every `hop` seconds.
    public static func cut(_ loudness: [Float], hop: TimeInterval, toTheEnd: Bool = false) -> TimeInterval? {
        let all = Double(loudness.count) * hop
        if toTheEnd { return all >= 0.3 ? all : nil }
        guard all >= least else { return nil }
        let audible = UtterancePlan.audible(loudness)
        var best: TimeInterval?, quietFrom: Int?
        for index in 0...loudness.count {
            let isQuiet = index < loudness.count && loudness[index] <= audible
            if isQuiet { quietFrom = quietFrom ?? index; continue }
            defer { quietFrom = nil }
            guard let from = quietFrom else { continue }
            let length = Double(index - from) * hop, middle = Double(from + index) / 2 * hop
            guard length >= pause, middle >= least, middle >= usual || length >= finished else { continue }
            best = middle
        }
        if let best { return best }
        guard all >= most else { return nil }
        return UtterancePlan.quietest(from: usual, to: all - 1, loudness: loudness, hop: hop)
    }

    /// Whisper's lines in place of the preview of the same stretch.
    public static func placing(_ lines: [TranscriptSegment], over segments: [TranscriptSegment], in range: ClosedRange<TimeInterval>) -> [TranscriptSegment] {
        (segments.filter { segment in
            !range.contains((segment.startMediaTime + segment.endMediaTime) / 2) || segment.isLanguageOverridden || isMissed(segment, by: lines)
        } + lines).sorted { ($0.startMediaTime, $0.endMediaTime) < ($1.startMediaTime, $1.endMediaTime) }
    }

    /// Whether a line of the preview still belongs in the transcript when it comes.
    public static func isWanted(_ segment: TranscriptSegment, beside segments: [TranscriptSegment], readUpTo: TimeInterval) -> Bool {
        (segment.startMediaTime + segment.endMediaTime) / 2 > readUpTo
            || isMissed(segment, by: segments.filter { $0.engineIdentifier?.hasPrefix("whisper") == true })
    }

    /// Real words at a time for which Whisper has nothing. A word or two may be a cough.
    private static func isMissed(_ segment: TranscriptSegment, by lines: [TranscriptSegment]) -> Bool {
        segment.text.split(whereSeparator: \.isWhitespace).count >= 3 && (segment.confidence ?? 0) >= 0.4
            && !lines.contains { $0.startMediaTime < segment.endMediaTime - 0.2 && $0.endMediaTime > segment.startMediaTime + 0.2 }
    }
}
