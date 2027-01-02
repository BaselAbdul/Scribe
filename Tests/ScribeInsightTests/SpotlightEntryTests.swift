import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight

@Suite("SpotlightEntry")
struct SpotlightEntryTests {
    @Test("Names and open promises, and not a word of what was said")
    func what() {
        var session = Session(title: "Budget call", duration: 60, tracks: [], transcript: [TranscriptSegment(text: "a secret thing was said", startMediaTime: 0, endMediaTime: 2, source: .mixed)])
        session.people = [SessionPerson(id: "you", isUser: true), SessionPerson(id: "a", name: "Rishi")]
        func promise(_ text: String, _ owner: String, _ state: InsightState = .open, verdict: Verdict? = nil) -> Insight {
            var one = Insight(kind: .commitment, text: text, ownerID: owner, evidence: [Evidence(lineIDs: [], quote: "a secret thing was said", start: 0, end: 1, origin: .speech)], state: state); one.verdict = verdict; return one
        }
        let insights = MeetingInsights(sessionID: session.id, transcriptFingerprint: "", modelID: "", brief: [BriefLine(text: "It went well.", insightIDs: [])],
                                       insights: [promise("Send it", "you"), promise("Fix it", "a"), promise("Old", "you", .done), promise("Sun", "you", verdict: .misheard)], coverage: [])
        let entries = SpotlightEntry.make(session, insights)
        #expect(entries.map(\.title) == ["Budget call", "Send it", "Fix it"] && entries.map(\.text) == ["It went well.", "You, Budget call", "Rishi, Budget call"])
        #expect(entries.allSatisfy { !($0.title + $0.text).contains("secret") } && Set(entries.map(\.id)).count == 3)
        session.isSample = true
        #expect(SpotlightEntry.make(session, insights).isEmpty)
    }
}
