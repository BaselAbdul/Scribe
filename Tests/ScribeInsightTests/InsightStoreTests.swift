import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight

@Suite("InsightStore")
struct InsightStoreTests {

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("insight-\(UUID().uuidString)")

    static func insight(_ text: String, kind: InsightKind = .commitment, at start: Double = 10,
                        state: InsightState = .open, author: InsightAuthor = .local) -> Insight {
        Insight(kind: kind, text: text, evidence: [Evidence(lineIDs: [UUID()], quote: "I will send it", start: start,
                                                            end: start + 3, origin: .speech)],
                state: state, author: author)
    }

    static func meeting(_ insights: [Insight], id: UUID = UUID()) -> MeetingInsights {
        MeetingInsights(sessionID: id, transcriptFingerprint: "f", modelID: "test", brief: [], insights: insights, coverage: [])
    }

    @Test("Insights survive being saved")
    func roundTrip() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = InsightStore(store: SessionStore(root: root))
        var saved = Self.meeting([Self.insight("Send the plan", state: .dismissed(.notImportant))])
        saved.brief = [BriefLine(text: "The plan goes out.", insightIDs: [saved.insights[0].id])]
        saved.coverage = [CoverageSpan(start: 0, end: 60, status: .used)]
        #expect(try store.load(saved.sessionID) == nil)
        // The folder is the recording. Without it there is none.
        #expect(throws: (any Error).self) { try store.save(saved) }
        #expect(!FileManager.default.fileExists(atPath: store.url(for: saved.sessionID).deletingLastPathComponent().path))
        try SessionStore(root: root).createDirectory(for: saved.sessionID)
        try store.save(saved)
        #expect(try store.load(saved.sessionID) == saved)
    }

    @Test("A damaged file is reported, and kept when a new one is written")
    func corrupt() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = SessionStore(root: root), store = InsightStore(store: sessions), id = UUID()
        try sessions.createDirectory(for: id)
        try Data("not json".utf8).write(to: store.url(for: id))
        #expect(throws: (any Error).self) { try store.load(id) }
        try store.save(Self.meeting([], id: id))
        #expect(try store.load(id) != nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: sessions.directory(for: id).path)
        #expect(names.contains { $0.hasPrefix("insights.damaged") })
    }

    @Test("What the user decided survives the meeting being understood again")
    func choicesSurvive() {
        let done = Self.insight("Send plan", at: 10, state: .done), wrong = Self.insight("Buy a boat", at: 50, state: .dismissed(.wrong))
        let mine = Self.insight("Call the bank", at: 90, author: .user), untouched = Self.insight("Old wording", at: 130)
        let old = Self.meeting([done, wrong, mine, untouched])
        let fresh = Self.meeting([Self.insight("Send the revised plan", at: 11), Self.insight("Purchase boat", at: 51),
                                  Self.insight("Something new", at: 200)])
        let kept = fresh.keepingChoices(from: old)
        #expect(kept.insights.first { $0.text == "Send the revised plan" }?.state == .done)
        #expect(kept.insights.first { $0.text == "Send the revised plan" }?.id == done.id)
        #expect(kept.insights.first { $0.text == "Purchase boat" }?.state == .dismissed(.wrong))
        #expect(kept.insights.contains { $0.id == mine.id })
        #expect(!kept.insights.contains { $0.text == "Old wording" })
        #expect(kept.insights.count == 4)
    }

    @Test("A different kind of thing at the same moment is not the same thing")
    func kindsDoNotMix() {
        let old = Self.meeting([Self.insight("Risk", kind: .risk, state: .done)])
        #expect(Self.meeting([Self.insight("Promise")]).keepingChoices(from: old).insights.first { $0.text == "Promise" }?.state == .open)
    }
}
