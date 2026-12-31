import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight

/// Which doubtful moments are worth a person's time.
@Suite("UnclearQueue")
struct UnclearQueueTests {

    static func line(_ text: String, at: Double, certainty: Certainty = .unclear, alternatives: [String]? = ["one reading", "another"]) -> TranscriptSegment {
        var segment = TranscriptSegment(text: text, startMediaTime: at, endMediaTime: at + 2, source: .mixed)
        segment.certainty = certainty
        segment.alternatives = alternatives?.map { Witness(engine: "e", language: .english, text: $0, confidence: nil) }
        return segment
    }

    static func session(_ lines: [TranscriptSegment]) -> Session { Session(duration: 1_000, tracks: [], transcript: lines) }

    static func insights(_ session: Session, using line: TranscriptSegment, kind: InsightKind = .commitment, smallTalk: [TranscriptSegment] = []) -> MeetingInsights {
        MeetingInsights(sessionID: session.id, transcriptFingerprint: "", modelID: "", brief: [], insights: [
            Insight(kind: kind, text: "x", evidence: [Evidence(lineIDs: [line.id], quote: line.text, start: line.startMediaTime, end: line.endMediaTime, origin: .speech)])],
            coverage: smallTalk.map { CoverageSpan(start: $0.startMediaTime, end: $0.endMediaTime, status: .smallTalk) })
    }

    @Test("A promise in doubt comes before a number in doubt, and both before chatter")
    func importance() {
        let plain = Self.line("we were talking about that thing", at: 0), number = Self.line("it costs 40 thousand", at: 10), promise = Self.line("send it over then", at: 20)
        let session = Self.session([plain, number, promise])
        #expect(UnclearQueue.make(session: session, insights: Self.insights(session, using: promise), corrections: .init()).map(\.lineID) == [promise.id, number.id, plain.id])
    }

    @Test("Eight at most, and nothing already answered")
    func limits() {
        let lines = (0..<20).map { Self.line("we said something here \($0)", at: Double($0) * 10) }
        let session = Self.session(lines)
        #expect(UnclearQueue.make(session: session, insights: nil, corrections: .init()).count == 8)
        var answered = Corrections()
        answered.set("we said something here", for: lines[0])
        #expect(!UnclearQueue.make(session: session, insights: nil, corrections: answered).contains { $0.lineID == lines[0].id })
    }

    @Test("Small talk and sure lines are never asked about")
    func neverAsked() {
        let chat = Self.line("the biryani was nice", at: 0), sure = Self.line("ship on Monday", at: 10, certainty: .sure)
        let session = Self.session([chat, sure])
        #expect(UnclearQueue.make(session: session, insights: Self.insights(session, using: sure, smallTalk: [chat]), corrections: .init()).isEmpty)
    }

    @Test("Each reading is offered once, the current one first")
    func readings() {
        let line = Self.line("send it Friday", at: 0, alternatives: ["send it Friday", "Send it Friday.", "sent it Friday", "", "send in Friday", "fourth"])
        let moment = UnclearQueue.make(session: Self.session([line]), insights: nil, corrections: .init())[0]
        #expect(moment.readings == ["send it Friday", "sent it Friday", "send in Friday"])
    }

    // MARK: Corrections

    @Test("A correction changes the line, settles it, and survives a new transcript")
    func corrections() throws {
        let line = Self.line("the hosting budget is fourteen thousand", at: 50)
        var corrections = Corrections()
        corrections.set("the hosting budget is forty thousand", for: line)
        var session = Self.session([line])
        #expect(corrections.apply(to: &session) == 1)
        #expect(session.transcript[0].text == "the hosting budget is forty thousand" && session.transcript[0].certainty == .sure)

        // Improved again: new ids, slightly different times and words.
        var again = Self.session([Self.line("hosting budget is fourteen thousand", at: 50.6), Self.line("something else entirely", at: 51)])
        #expect(corrections.apply(to: &again) == 1)
        #expect(again.transcript.map(\.text) == ["the hosting budget is forty thousand", "something else entirely"])

        let coded = try JSONDecoder().decode(Corrections.self, from: JSONEncoder().encode(corrections))
        #expect(coded == corrections)
    }

    @Test("A correction is never put on a line it was not about")
    func wrongPlace() {
        let line = Self.line("the hosting budget is fourteen thousand", at: 50)
        var corrections = Corrections()
        corrections.set("the hosting budget is forty thousand", for: line)
        var other = Self.session([Self.line("okay thank you everyone goodbye", at: 50)])
        #expect(corrections.apply(to: &other) == 0)
        #expect(other.transcript[0].text == "okay thank you everyone goodbye")
    }

    @Test("Applying the same corrections twice changes nothing the second time")
    func idempotent() {
        let line = Self.line("fourteen thousand rupees for hosting", at: 5)
        var corrections = Corrections(), session = Self.session([line])
        corrections.set("forty thousand rupees for hosting", for: line)
        _ = corrections.apply(to: &session)
        let once = session
        #expect(corrections.apply(to: &session) == 0)
        #expect(session.transcript == once.transcript)
    }
}
