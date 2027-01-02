import Foundation
import ScribeCore

/// What Spotlight may know about a meeting: its name, the short summary, and the promises.
/// Never what was said.
public struct SpotlightEntry: Sendable, Equatable {
    public var id: String
    public var title: String
    public var text: String
    public var date: Date
    public var sessionID: UUID

    public static func make(_ session: Session, _ insights: MeetingInsights?) -> [SpotlightEntry] {
        guard session.isSample != true, !session.isAlwaysListening else { return [] }
        let brief = insights?.brief.map(\.text).joined(separator: " ") ?? ""
        var all = [SpotlightEntry(id: "meeting-\(session.id.uuidString)", title: session.title, text: brief, date: session.createdAt, sessionID: session.id)]
        for insight in insights?.insights ?? [] where insight.kind == .commitment && insight.state == .open && insight.isProminent && insight.certainty != .unclear {
            let who = (session.people ?? []).first { $0.id == insight.ownerID }.map { $0.isUser ? "You" : $0.displayName } ?? "Nobody yet"
            all.append(SpotlightEntry(id: "promise-\(insight.id.uuidString)", title: insight.text, text: "\(who), \(session.title)", date: session.createdAt, sessionID: session.id))
        }
        return all
    }
}
