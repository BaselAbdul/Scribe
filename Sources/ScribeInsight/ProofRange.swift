import Foundation

/// The stretch of a recording to play as proof of something.
public enum ProofRange {
    static let before = 2.0, after = 1.0, shortest = 3.0, longest = 30.0

    public static func around(_ evidence: Evidence, duration: TimeInterval) -> ClosedRange<TimeInterval> {
        let from = max(0, evidence.start - before)
        var to = min(duration, min(evidence.end, evidence.start + longest) + after)
        to = min(duration, max(to, from + shortest))
        return min(from, max(0, to - shortest))...max(to, min(from, max(0, to - shortest)))
    }
}
