import Foundation

/// Finds where the talk changes from one language to another.
///
/// People do it without a pause, and when somebody else answers in another language
/// there is often no pause either. A recogniser is told one language for each piece it is
/// given. The part that is in the other one it translates, or leaves out.
public enum LanguageCuts {
    /// What one short window sounded like. `nil` when that could not be told.
    public struct Window: Sendable, Equatable {
        public var start: TimeInterval
        public var end: TimeInterval
        public var family: LanguageRouter.Family?

        public init(start: TimeInterval, end: TimeInterval, family: LanguageRouter.Family?) {
            (self.start, self.end, self.family) = (start, end, family)
        }
    }

    /// Two windows in a row. One alone is "demo" or "budget" in the middle of a sentence in
    /// Urdu, and cutting there would break the sentence.
    private static let enough = 2

    /// Stretches of time to look in for the best place to cut.
    public static func changes(in windows: [Window]) -> [ClosedRange<TimeInterval>] {
        var runs: [(family: LanguageRouter.Family, first: Window, last: Window, count: Int)] = []
        for window in windows {
            guard let family = window.family else { continue }
            if runs.last?.family == family { runs[runs.count - 1].last = window; runs[runs.count - 1].count += 1 } else { runs.append((family, window, window, 1)) }
        }
        var kept: [(family: LanguageRouter.Family, first: Window, last: Window)] = []
        for run in runs where run.count >= enough {
            if kept.last?.family == run.family { kept[kept.count - 1].last = run.last } else { kept.append((run.family, run.first, run.last)) }
        }
        return zip(kept, kept.dropFirst()).map { before, after in
            let a = (before.last.start + before.last.end) / 2, b = (after.first.start + after.first.end) / 2
            return min(a, b)...max(a, b)
        }
    }

    /// How much of a stretch sounded English. `nil` when that could not be told.
    public static func english(_ windows: [Window], in range: ClosedRange<TimeInterval>) -> Double? {
        let known = windows.filter { range.contains(($0.start + $0.end) / 2) }.compactMap(\.family)
        return known.isEmpty ? nil : Double(known.count { $0 == .english }) / Double(known.count)
    }

    /// Two halves, cut at the quietest moment near the middle. `nil` when it is too short.
    public static func halves(_ piece: PlannedUtterance, loudness: [Float], hop: TimeInterval) -> (PlannedUtterance, PlannedUtterance)? {
        let length = piece.end - piece.start
        guard length >= 6 else { return nil }
        let cut = UtterancePlan.quietest(from: piece.start + length * 0.3, to: piece.start + length * 0.7, loudness: loudness, hop: hop)
        guard cut - piece.start >= 1, piece.end - cut >= 1 else { return nil }
        var first = piece, second = piece
        first.end = cut
        second.start = cut
        return (first, second)
    }

    /// Cuts one piece wherever the language changes, at the quietest moment there.
    public static func split(_ piece: PlannedUtterance, windows: [Window], loudness: [Float], hop: TimeInterval) -> [PlannedUtterance] {
        var pieces: [PlannedUtterance] = [], rest = piece
        for change in changes(in: windows) {
            let cut = UtterancePlan.quietest(from: change.lowerBound, to: change.upperBound, loudness: loudness, hop: hop)
            guard cut - rest.start >= 0.6, rest.end - cut >= 0.6 else { continue }
            var first = rest
            first.end = cut
            rest.start = cut
            pieces.append(first)
        }
        return pieces + [rest]
    }
}
