import Foundation
import ScribeCore

/// Turns everything found into one list with each thing in it once.
public enum InsightMerger {

    /// - Parameter same: asked only about pairs that might be the same thing and
    ///   cannot be told apart by rule. When it is not sure it should say no: seeing
    ///   something twice is a nuisance, and losing it is a failure.
    public static func merge(_ insights: [Insight],
                             same: (Insight, Insight) async -> Bool) async -> [Insight] {
        var merged: [Insight] = []
        for insight in insights.sorted(by: { $0.firstHeard < $1.firstHeard }) {
            var match: Int?
            for index in merged.indices where merged[index].kind == insight.kind {
                switch relation(merged[index], insight) {
                case .same: match = index
                case .different: continue
                case .unsure: if await same(merged[index], insight) { match = index }
                }
                if match != nil { break }
            }
            if let match { merged[match] = updated(merged[match], with: insight) } else { merged.append(insight) }
        }
        return merged
    }

    private enum Relation { case same, different, unsure }

    private static func relation(_ a: Insight, _ b: Insight) -> Relation {
        let shared = words(a.text).intersection(words(b.text)).count
        let smaller = min(words(a.text).count, words(b.text).count)
        let alike = smaller == 0 ? 0 : Double(shared) / Double(smaller)
        let sameOwner = a.ownerID == b.ownerID || a.ownerID == nil || b.ownerID == nil
        let sameLine = a.evidence.contains { one in b.evidence.contains { !Set(one.lineIDs).isDisjoint(with: $0.lineIDs) } }
        // One breath can hold two promises. "Send the plan to Ali" and "send the plan to
        // Sara" are two thirds the same, and not the same.
        if sameLine, sameOwner {
            if alike >= 0.8 { return .same }
            return alike >= 0.3 || quotesAlike(a, b) >= 0.6 ? .unsure : .different
        }
        guard sameOwner, shared >= 2 || alike >= 0.5 else { return .different }
        return .unsure
    }

    private static func share(_ a: Set<String>, _ b: Set<String>) -> Double {
        let smaller = min(a.count, b.count)
        return smaller == 0 ? 0 : Double(a.intersection(b).count) / Double(smaller)
    }

    private static func quotesAlike(_ a: Insight, _ b: Insight) -> Double {
        share(words(a.evidence.map(\.quote).joined(separator: " ")), words(b.evidence.map(\.quote).joined(separator: " ")))
    }

    /// Whether the second is only the first in other words, as far as can be told by rule.
    public static func isRepeat(_ a: Insight, _ b: Insight) -> Bool {
        guard a.kind == b.kind, a.evidence.contains(where: { one in b.evidence.contains { !Set(one.lineIDs).isDisjoint(with: $0.lineIDs) } }) else { return false }
        let alike = share(words(a.text), words(b.text))
        return alike >= 0.8 || alike >= 0.5 && quotesAlike(a, b) >= 0.8
    }

    /// Which finding of an earlier reading is which of a later one, each used once.
    ///
    /// - Returns: for the place of an old one, the place of the new one.
    public static func pairs(_ old: [Insight], with new: [Insight]) -> [Int: Int] {
        var found: [Int: Int] = [:], taken: Set<Int> = []
        for (index, one) in old.enumerated() {
            if let same = new.firstIndex(where: { $0.id == one.id }) { found[index] = same; taken.insert(same) }
        }
        func meet(_ a: Insight, _ b: Insight) -> Bool { a.kind == b.kind && a.evidence.contains { one in b.evidence.contains { $0.overlaps(one) } } }
        var possible: [(old: Int, new: Int, score: Double)] = []
        for (index, one) in old.enumerated() where found[index] == nil {
            for (place, other) in new.enumerated() where !taken.contains(place) && meet(one, other) {
                let text = share(words(one.text), words(other.text)), quote = quotesAlike(one, other)
                // Worded quite differently, it is still the same if nothing else on either
                // side could be meant.
                let isAlone = old.count { meet($0, other) } == 1 && new.count { meet(one, $0) } == 1
                if text >= 0.5 || quote >= 0.6 || isAlone { possible.append((index, place, 2 * text + quote)) }
            }
        }
        for pair in possible.sorted(by: { ($0.score, $1.old) > ($1.score, $0.old) }) where found[pair.old] == nil && !taken.contains(pair.new) {
            found[pair.old] = pair.new
            taken.insert(pair.new)
        }
        return found
    }

    /// The later word on something counts, and what it replaced is remembered.
    private static func updated(_ earlier: Insight, with later: Insight) -> Insight {
        var insight = earlier
        let isNews = later.firstHeard > earlier.firstHeard
        if isNews, let phrase = later.duePhrase, let before = earlier.duePhrase, later.dueDate != earlier.dueDate {
            insight.history.append(InsightChange(from: before, to: phrase, at: later.firstHeard))
        } else if isNews, later.duePhrase == nil || earlier.duePhrase == nil, later.kind == .decision,
                  words(later.text) != words(earlier.text) {
            insight.history.append(InsightChange(from: earlier.text, to: later.text, at: later.firstHeard))
        }
        if isNews { insight.text = later.text }
        if later.duePhrase != nil, isNews || earlier.duePhrase == nil {
            insight.duePhrase = later.duePhrase
            insight.dueDate = later.dueDate
        }
        insight.ownerID = later.ownerID ?? earlier.ownerID
        insight.evidence += later.evidence.filter { new in !insight.evidence.contains { $0.lineIDs == new.lineIDs } }
        insight.evidence.sort { $0.start < $1.start }
        if later.certainty == .sure || insight.certainty == .unclear { insight.certainty = later.certainty }
        return insight
    }

    /// Whether two short titles are about the same subject.
    public static func isAlike(_ a: String, _ b: String) -> Bool {
        let one = words(a), other = words(b)
        return !one.isEmpty && Double(one.intersection(other).count) >= 0.6 * Double(min(one.count, other.count)) && !other.isEmpty
    }

    static func words(_ text: String) -> Set<String> {
        Set(EvidenceMatcher.words(text).map(\.plain).filter { $0.count > 2 && !common.contains($0) })
    }

    private static let common: Set<String> = ["the", "and", "for", "will", "that", "this", "with", "are", "was", "has", "have",
                                              "been", "from", "into", "about", "before", "after", "need", "needs", "should"]
}
