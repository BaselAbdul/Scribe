import Foundation
import ScribeCore

/// What is worth knowing ten minutes before meeting somebody again.
///
/// Only from what was found and proved before. Nothing is written by a model here.
public struct BeforeMeeting: Sendable, Equatable {
    public struct Open: Sendable, Equatable, Identifiable {
        public var id: UUID
        public var text: String
        public var owner: String
        public var when: String?
        public var meeting: String
        public var sessionID: UUID
    }
    public struct LastTime: Sendable, Equatable {
        public var title: String
        public var date: Date
        public var lines: [String]
        public var sessionID: UUID
    }

    public var title: String
    public var yours: [Open]
    public var theirs: [Open]
    public var lastTime: LastTime?

    public static func make(title: String, people: [String], meetings: [(session: Session, insights: MeetingInsights)]) -> BeforeMeeting? {
        func parts(_ name: String) -> Set<String> { Set(EvidenceMatcher.plainWords(name).filter { $0.count > 2 }) }
        let wanted = people.map(parts)
        func isSame(_ name: String) -> Bool { let other = parts(name); return wanted.contains { !$0.isDisjoint(with: other) } }
        let plain = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let common = meetings.filter { session, _ in
            let there = (session.people ?? []).compactMap(\.name) + (session.invited ?? [])
            return there.contains(where: isSame) || !plain.isEmpty && session.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == plain
        }.sorted { $0.session.createdAt > $1.session.createdAt }
        guard !common.isEmpty else { return nil }

        var yours: [Open] = [], theirs: [Open] = []
        for (session, insights) in common {
            let people = session.people ?? []
            for insight in insights.insights where insight.kind == .commitment && insight.state == .open && insight.isProminent && insight.certainty != .unclear {
                let person = people.first { $0.id == insight.ownerID }, isMine = person?.isUser == true || insight.ownerID == SessionPerson.userID
                let open = Open(id: insight.id, text: insight.text, owner: isMine ? "You" : person?.displayName ?? "Nobody yet",
                                when: insight.dueDate.map { $0.formatted(.dateTime.weekday(.wide).day().month()) }, meeting: session.title, sessionID: session.id)
                if isMine { yours.append(open) } else { theirs.append(open) }
            }
        }
        let last = common.first { !$0.insights.brief.isEmpty }.map { LastTime(title: $0.session.title, date: $0.session.createdAt, lines: $0.insights.brief.prefix(2).map(\.text), sessionID: $0.session.id) }
        guard !yours.isEmpty || !theirs.isEmpty || last != nil else { return nil }
        return BeforeMeeting(title: title, yours: Array(yours.prefix(4)), theirs: Array(theirs.prefix(4)), lastTime: last)
    }
}
