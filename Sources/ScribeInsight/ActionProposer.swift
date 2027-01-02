import Foundation
import ScribeCore

/// A reminder that is ready to be added, and waits for a yes.
public struct ReadyAction: Sendable, Equatable, Identifiable {
    public var insightID: UUID
    public var sessionID: UUID
    public var title: String
    public var due: Date?
    /// Asked when the day is not known. Scribe does not fill in a guess.
    public var question: String?
    public var evidence: Evidence
    public var id: UUID { insightID }
}

public enum ActionProposer {
    static let most = 5

    /// - Parameter answered: findings already added or turned down. Neither is
    ///   offered twice.
    public static func make(_ meeting: MeetingInsights, people: [SessionPerson], answered: Set<UUID>, policy: ActionPolicy) -> [ReadyAction] {
        guard policy.allowed(.addReminder) > .off else { return [] }
        let user = people.first(where: \.isUser)?.id ?? SessionPerson.userID
        return meeting.insights.filter {
            $0.kind == .commitment && $0.ownerID == user && $0.state == .open && $0.certainty != .unclear && !answered.contains($0.id)
        }.sorted { ($0.dueDate ?? .distantFuture, $0.firstHeard) < ($1.dueDate ?? .distantFuture, $1.firstHeard) }
            .prefix(most).compactMap { insight in
                guard let evidence = insight.evidence.last else { return nil }
                let question = insight.dueDate != nil ? nil
                    : insight.duePhrase.map { "When? You said \(MeetingPageModel.isolated($0))." } ?? "When? No day was said."
                return ReadyAction(insightID: insight.id, sessionID: meeting.sessionID, title: insight.text, due: insight.dueDate, question: question, evidence: evidence)
            }
    }
}

/// A message to everyone who was there, for the user to read, change and send.
public enum FollowUp {
    public static func draft(title: String, date: Date, insights: MeetingInsights, people: [SessionPerson], yourName: String) -> String {
        let clear = insights.insights.filter { !$0.isDismissed && $0.isProminent && $0.certainty != .unclear && $0.state != .done }
        func name(_ insight: Insight) -> String {
            guard let id = insight.ownerID else { return "Nobody yet" }
            let person = people.first { $0.id == id }
            return person?.isUser == true || id == SessionPerson.userID ? yourName : person?.displayName ?? SessionPerson(id: id).displayName
        }
        func list(_ heading: String, _ kind: InsightKind, _ line: (Insight) -> String) -> String? {
            let lines = clear.filter { $0.kind == kind }.map { "- \(line($0))" }
            return lines.isEmpty ? nil : "\(heading)\n" + lines.joined(separator: "\n")
        }
        return ["Hi all,\n\nHere is what we agreed in \(title) on \(date.formatted(.dateTime.weekday(.wide).day().month(.wide))).",
                list("Decided", .decision) { $0.text },
                list("Who is doing what", .commitment) { insight in
                    let due = insight.dueDate.map { " (by \($0.formatted(.dateTime.weekday(.wide).day().month())))" } ?? ""
                    return "\(name(insight)): \(insight.text)\(due)"
                },
                list("Still open", .openQuestion) { $0.text },
                "Please tell me if I have anything wrong.\n\n\(yourName)"].compactMap(\.self).joined(separator: "\n\n")
    }
}
