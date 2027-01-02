import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight

/// What is still open with the people you are about to meet, each from a meeting that is named.
@Suite("BeforeMeeting")
struct BeforeMeetingTests {
    static func session(_ title: String, day: Double, people: [String], invited: [String]? = nil) -> Session {
        var session = Session(title: title, createdAt: Date(timeIntervalSince1970: day * 86_400), duration: 600, tracks: [])
        session.people = [SessionPerson(id: "you", isUser: true)] + people.enumerated().map { SessionPerson(id: "s\($0)", name: $1) }
        session.invited = invited
        return session
    }
    static func insights(_ session: Session, _ promises: [(String, String, InsightState)], brief: [String] = []) -> MeetingInsights {
        MeetingInsights(sessionID: session.id, transcriptFingerprint: "", modelID: "m", brief: brief.map { BriefLine(text: $0, insightIDs: []) }, insights: promises.map { text, owner, state in
            Insight(kind: .commitment, text: text, ownerID: owner, evidence: [Evidence(lineIDs: [UUID()], quote: "q", start: 1, end: 2, origin: .speech)], state: state)
        }, coverage: [])
    }
    static let review = session("Sprint review", day: 10, people: ["Rishi Mehta"]), lunch = session("Lunch", day: 12, people: ["Sana Khan"]), old = session("Sprint review", day: 3, people: [], invited: ["Rishi Mehta"])
    static let known: [(session: Session, insights: MeetingInsights)] = [(review, insights(review, [("Send the contract", "you", .open), ("Fix the login", "s0", .open), ("Old thing", "you", .done)], brief: ["The launch is on Monday.", "b", "c"])), (lunch, insights(lunch, [("Bring a cake", "you", .open)])), (old, insights(old, [], brief: ["older"]))]

    static func make(_ title: String, _ people: [String]) -> BeforeMeeting? { BeforeMeeting.make(title: title, people: people, meetings: known) }

    @Test("Open promises both ways, with people you meet again, and where each is from")
    func open() throws {
        let card = try #require(Self.make("Planning", ["Rishi Mehta"]))
        #expect(card.yours.map(\.text) == ["Send the contract"] && card.theirs.map(\.text) == ["Fix the login"])
        #expect(card.yours.first?.meeting == "Sprint review" && card.yours.first?.sessionID == Self.review.id)
        #expect(card.lastTime?.lines == ["The launch is on Monday.", "b"] && card.lastTime?.sessionID == Self.review.id)
    }

    @Test("Nobody in common and another name gives nothing")
    func nothing() {
        #expect(Self.make("Planning", ["Omar"]) == nil && Self.make("Planning", []) == nil)
        // Part of a name inside another word is not a person.
        #expect(Self.make("Planning", ["Ris"]) == nil)
    }

    @Test("The same meeting as last week is known by its name")
    func sameTitle() { #expect(Self.make("sprint review", [])?.yours.map(\.text) == ["Send the contract"]) }
}
