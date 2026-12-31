import Foundation
import Testing
@testable import ScribeInsight

/// The same thing said twice is one thing, and the last word on it counts.
@Suite("InsightMerger")
struct InsightMergerTests {

    static func promise(_ text: String, line: Int, due: String? = nil, day: Int? = nil, owner: String? = "you",
                        kind: InsightKind = .commitment) -> Insight {
        Insight(kind: kind, text: text, ownerID: owner, duePhrase: due,
                dueDate: day.map { Date(timeIntervalSince1970: Double($0) * 86_400) },
                evidence: [Evidence(lineIDs: [UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", line))!],
                                    quote: text, start: Double(line) * 10, end: Double(line) * 10 + 5, origin: .speech)])
    }

    @Test("One line read in two overlapping chapters is one promise")
    func overlappingChapters() async {
        let asked = Counter()
        let merged = await InsightMerger.merge([Self.promise("Send the revised plan", line: 3), Self.promise("Send revised plan", line: 3)]) { _, _ in
            asked.add("same"); return false
        }
        #expect(merged.count == 1)
        #expect(merged[0].evidence.count == 1 && merged[0].history.isEmpty)
        #expect(asked["same"] == 0)
    }

    @Test("A promise that moves is one promise, on the later day, and says so")
    func laterBeatsEarlier() async {
        let merged = await InsightMerger.merge([Self.promise("Send the plan", line: 2, due: "Friday", day: 5),
                                                Self.promise("Send the plan", line: 40, due: "Monday", day: 8)]) { _, _ in true }
        #expect(merged.count == 1)
        #expect(merged[0].duePhrase == "Monday")
        #expect(merged[0].history == [InsightChange(from: "Friday", to: "Monday", at: 400)])
        #expect(merged[0].evidence.count == 2)
    }

    @Test("Order of discovery does not matter, only order in the meeting")
    func orderInTheMeeting() async {
        let merged = await InsightMerger.merge([Self.promise("Send the plan", line: 40, due: "Monday", day: 8),
                                                Self.promise("Send the plan", line: 2, due: "Friday", day: 5)]) { _, _ in true }
        #expect(merged[0].duePhrase == "Monday")
    }

    @Test("Mentioning it again without a date does not take the date away")
    func dateSurvives() async {
        let merged = await InsightMerger.merge([Self.promise("Send the plan", line: 2, due: "Friday", day: 5),
                                                Self.promise("Send the plan", line: 9)]) { _, _ in true }
        #expect(merged[0].duePhrase == "Friday" && merged[0].history.isEmpty)
    }

    /// Seeing something twice is a nuisance. Losing one is a failure.
    @Test("When in doubt, both are kept")
    func doubtKeepsBoth() async {
        #expect(await InsightMerger.merge([Self.promise("Send the plan", line: 2), Self.promise("Send the invoice", line: 9)]) { _, _ in false }.count == 2)
    }

    @Test("Two promises in one breath stay two")
    func twoInOneLine() async {
        let merged = await InsightMerger.merge([Self.promise("Send the plan", line: 2), Self.promise("Book the meeting room", line: 2, owner: "speaker-1")]) { _, _ in false }
        #expect(merged.count == 2)
    }

    /// "Inform the client" and "talk to the client" share one word and are two jobs.
    @Test("One word in common is not enough to wonder about")
    func oneSharedWord() async {
        let asked = Counter()
        let merged = await InsightMerger.merge([Self.promise("Inform the client about the shipping date", line: 2), Self.promise("Talk to the client personally this evening", line: 40)]) { _, _ in asked.add("x"); return true }
        #expect(merged.count == 2 && asked["x"] == 0)
    }

    @Test("Different kinds are never merged, and nothing in common is never asked about")
    func neverAsked() async {
        let asked = Counter()
        let merged = await InsightMerger.merge([Self.promise("Send the plan", line: 2), Self.promise("Plan may slip", line: 3, kind: .risk),
                                                Self.promise("Paint the office", line: 9, owner: "speaker-1")]) { _, _ in asked.add("x"); return true }
        #expect(merged.count == 3 && asked["x"] == 0)
    }
}
