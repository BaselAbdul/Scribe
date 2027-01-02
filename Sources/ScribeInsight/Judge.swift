import Foundation
import ScribeCore

/// Whether a finding is worth somebody's time.
///
/// The model that finds things is told to miss nothing, and so it also lists what nobody
/// would miss. This is the second opinion. It never removes anything: what does not matter is
/// folded away, and can be opened.
public enum Verdict: String, Codable, Sendable, CaseIterable {
    case real
    /// The words do not fit together, or do not fit this meeting.
    case misheard
    /// True, and nobody would miss it.
    case trivial
}

public enum Judge {
    /// What can be said without a model.
    public static func byRule(_ insight: Insight, unclear: Set<UUID>) -> Verdict? {
        // The user or another assistant put it there on purpose.
        if insight.author != .local || insight.state == .done { return .real }
        let lines = insight.evidence.flatMap(\.lineIDs)
        if !lines.isEmpty, lines.count(where: unclear.contains) * 2 > lines.count { return .misheard }
        return nil
    }

    /// What is done with a model's opinion.
    public static func settle(_ verdict: Verdict?, for insight: Insight, people: [SessionPerson]) -> Verdict {
        let isMine = people.first { $0.id == insight.ownerID }?.isUser == true
        // Scribe may think little of a promise. Whoever made it has to decide that.
        if verdict == .trivial, insight.kind == .commitment, isMine || insight.duePhrase != nil || insight.dueDate != nil { return .real }
        // And somebody who was worried should be heard.
        if verdict == .trivial, insight.kind == .risk { return .real }
        return verdict ?? .real
    }
}
