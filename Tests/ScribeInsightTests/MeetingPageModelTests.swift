import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight

/// What a meeting's page shows, and in what order.
@Suite("MeetingPageModel")
struct MeetingPageModelTests {

    static let people = [SessionPerson(id: "you", isUser: true), SessionPerson(id: "speaker-1", name: "Rishi")]

    static func insight(_ kind: InsightKind, _ text: String, owner: String? = nil, due: Double? = nil, phrase: String? = nil,
                        at: Double = 0, state: InsightState = .open, certainty: Certainty = .likely) -> Insight {
        Insight(kind: kind, text: text, ownerID: owner, duePhrase: phrase, dueDate: due.map { Date(timeIntervalSince1970: $0 * 86_400) },
                evidence: [Evidence(lineIDs: [UUID()], quote: "q", start: at, end: at + 1, origin: .speech)], state: state, certainty: certainty)
    }

    static func session(_ transcript: Int = 3) -> Session {
        var session = Session(duration: 60, tracks: [], transcript: (0..<transcript).map {
            TranscriptSegment(text: "line \($0)", startMediaTime: Double($0), endMediaTime: Double($0) + 1, source: .mixed)
        })
        session.people = people
        return session
    }

    static func page(_ insights: [Insight], discussed: [String] = [], session: Session = session(), fingerprint: String? = nil,
                     status: MeetingPageModel.Stage? = nil) -> MeetingPageModel {
        MeetingPageModel.make(session: session, insights: MeetingInsights(
            sessionID: session.id, transcriptFingerprint: fingerprint ?? TranscriptIndex.fingerprint(of: session.transcript), modelID: "m",
            brief: [BriefLine(text: "b", insightIDs: [])], insights: insights, alsoDiscussed: discussed, coverage: []), stage: status)
    }

    @Test("Sections come in the order that matters, and empty ones are not there")
    func order() {
        let page = Self.page([Self.insight(.idea, "i"), Self.insight(.risk, "r"), Self.insight(.decision, "d"), Self.insight(.disagreement, "x"),
                              Self.insight(.commitment, "theirs", owner: "speaker-1"), Self.insight(.commitment, "mine", owner: "you"),
                              Self.insight(.openQuestion, "q"), Self.insight(.keyFact, "k")], discussed: ["The canteen"])
        #expect(page.sections.map(\.title) == ["You promised", "Others promised", "Decided", "Open questions", "Risks", "Disagreements",
                                               "Worth knowing", "Ideas"])
        #expect(page.alsoDiscussed == ["The canteen"])
        #expect(Self.page([Self.insight(.decision, "d")]).sections.map(\.title) == ["Decided"])
    }

    @Test("Soonest first, then what has no date, in the order it was said")
    func due() {
        let page = Self.page([Self.insight(.commitment, "undated late", owner: "you", at: 9), Self.insight(.commitment, "later", owner: "you", due: 9),
                              Self.insight(.commitment, "undated", owner: "you", at: 2), Self.insight(.commitment, "sooner", owner: "you", due: 3)])
        #expect(page.sections[0].rows.map(\.insight.text) == ["sooner", "later", "undated", "undated late"])
    }

    @Test("When nothing could be proved, the page says so and offers to look again")
    func unproven() {
        let session = Self.session()
        func page(_ refused: Int?, _ found: [Insight] = []) -> MeetingPageModel {
            var insights = MeetingInsights(sessionID: session.id, transcriptFingerprint: TranscriptIndex.fingerprint(of: session.transcript), modelID: "m",
                                           brief: [BriefLine(text: "b", insightIDs: [])], insights: found, coverage: [])
            insights.refused = refused
            return MeetingPageModel.make(session: session, insights: insights, stage: nil)
        }
        #expect(page(5).stage == .unproven(5))
        #expect(page(5).stage.sentence == "Scribe noticed 5 things but could not find the exact words for them. The transcript may be unclear.")
        #expect(page(5).brief.isEmpty, "The same sentence twice helps nobody")
        #expect(page(1).stage.sentence.hasPrefix("Scribe noticed one thing but could not find the exact words for it."))
        #expect(page(0).stage == .ready && page(nil).stage == .ready)
        #expect(page(5, [Self.insight(.decision, "d")]).stage == .ready)
    }

    @Test("What does not matter is folded, and what was misheard is too, and both are there")
    func folded() {
        func judged(_ text: String, _ verdict: Verdict?) -> Insight { var one = Self.insight(.decision, text); one.verdict = verdict; return one }
        let page = Self.page([judged("ship it", .real), judged("old", nil), judged("the font is nice", .trivial), judged("sun on the table", .misheard), judged("blue", .trivial)])
        #expect(page.sections.map(\.title) == ["Decided"] && page.sections[0].rows.map(\.insight.text) == ["ship it", "old"])
        #expect(page.folds.map(\.title) == ["Smaller things", "Not sure Scribe heard these right"] && page.folds.map(\.rows.count) == [2, 1])
        #expect(Self.page([judged("ship it", .real)]).folds.isEmpty)
    }

    @Test("What was read by an older Scribe still opens")
    func olderFile() throws {
        let session = Self.session()
        var insights = MeetingInsights(sessionID: session.id, transcriptFingerprint: "f", modelID: "m", brief: [], insights: [], coverage: [])
        insights.refused = 3
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(insights)) as? [String: Any])
        #expect(object.removeValue(forKey: "refused") as? Int == 3)
        #expect(try JSONDecoder().decode(MeetingInsights.self, from: JSONSerialization.data(withJSONObject: object)).refused == nil)
    }

    @Test("What is done sinks, and what was removed is gone")
    func states() {
        let page = Self.page([Self.insight(.commitment, "done", owner: "you", due: 1, state: .done), Self.insight(.commitment, "open", owner: "you"),
                              Self.insight(.commitment, "wrong", owner: "you", state: .dismissed(.wrong))])
        #expect(page.sections[0].rows.map(\.insight.text) == ["open", "done"])
    }

    @Test("A long section folds after seven")
    func folding() {
        let section = Self.page((0..<9).map { Self.insight(.decision, "\($0)", at: Double($0)) }).sections[0]
        #expect(section.rows.count == 9 && section.shown == 7 && section.foldedTitle == "Show 2 more")
        #expect(Self.page((0..<7).map { Self.insight(.decision, "\($0)") }).sections[0].foldedTitle == nil)
    }

    @Test("What nobody said is written out and never left blank")
    func neverBlank() {
        let calendar = Calendar(identifier: .gregorian)
        let rows = Self.page([Self.insight(.commitment, "a", at: 1), Self.insight(.commitment, "b", owner: "speaker-1", phrase: "kal tak", at: 2)]).sections[0].rows
        #expect(rows[0].owner == "Nobody took this on" && rows[0].when == "No date was said")
        #expect(rows[1].owner == "Rishi" && rows[1].when == "\u{2068}“kal tak”\u{2069}, day not clear")
        _ = calendar
    }

    @Test("A meeting nobody has read yet shows how to have it read")
    func stages() {
        #expect(MeetingPageModel.make(session: Self.session(), insights: nil, stage: nil).stage == .notRead)
        #expect(MeetingPageModel.make(session: Self.session(0), insights: nil, stage: nil).stage == .noTranscript)
        #expect(Self.page([]).stage == .ready)
        #expect(Self.page([], fingerprint: "older").stage == .outOfDate)
        #expect(Self.page([], status: .reading(fraction: 0.5, label: "Reading part 2 of 4")).stage == .reading(fraction: 0.5, label: "Reading part 2 of 4"))
        let sentences = [MeetingPageModel.Stage.notRead, .noTranscript, .outOfDate, .waiting, .failed("why"), .reading(fraction: 0, label: "l")].map(\.sentence)
        #expect(Set(sentences).count == sentences.count && !sentences.contains(""))
    }

    /// Without this the full stop of an Urdu quote jumps to the wrong end of an
    /// English line.
    @Test("An Urdu quote is kept apart from the English around it")
    func isolates() {
        #expect(MeetingPageModel.isolated("کل تک") == "\u{2068}“کل تک”\u{2069}")
    }
}

/// The few seconds of sound that prove something was said.
@Suite("ProofRange")
struct ProofRangeTests {

    static func evidence(_ start: Double, _ end: Double) -> Evidence {
        Evidence(lineIDs: [UUID()], quote: "q", start: start, end: end, origin: .speech)
    }

    @Test("A little before and a little after, and never outside the recording")
    func range() {
        #expect(ProofRange.around(Self.evidence(10, 14), duration: 60) == 8...15)
        #expect(ProofRange.around(Self.evidence(1, 4), duration: 60) == 0...5)
        #expect(ProofRange.around(Self.evidence(56, 60), duration: 60) == 54...60)
    }

    @Test("Never so short that it is only a click")
    func shortest() {
        #expect(ProofRange.around(Self.evidence(0, 0), duration: 60) == 0...3)
        #expect(ProofRange.around(Self.evidence(60, 60), duration: 60) == 57...60)
        #expect(ProofRange.around(Self.evidence(1, 1), duration: 2) == 0...2)
    }

    @Test("A long passage is cut where a listener would lose patience")
    func longest() {
        let range = ProofRange.around(Self.evidence(10, 90), duration: 200)
        #expect(range.lowerBound == 8 && range.upperBound - range.lowerBound <= 33)
    }
}
