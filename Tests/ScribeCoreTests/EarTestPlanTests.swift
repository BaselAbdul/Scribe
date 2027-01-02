import Foundation
import Testing
@testable import ScribeCore

/// A blind comparison is worth something only if it is fair.
@Suite("EarTestPlan")
struct EarTestPlanTests {

    static func pair(_ n: Int, meeting: Int? = nil, old: String? = nil, new: String? = nil, seconds: Double = 5) -> EarPair {
        EarPair(id: "p\(n)", meeting: "m\(meeting ?? n)", audio: "\(n).wav", start: 1, end: 1 + seconds,
                old: old ?? "we shipped the blue train number \(n)", new: new ?? "we dropped the green plane number \(n)")
    }

    @Test("Readings that sound the same are never asked about")
    func sameSound() {
        let pairs = [Self.pair(1, old: "मैं कल भेज दूँगा", new: "main kal bhej dunga"), Self.pair(2, old: "Okay, we ship on Monday.", new: "okay we ship on monday"), Self.pair(3),
                     // The sound differs by a letter and the spelling shown does not.
                     Self.pair(4, old: "client کو بجٹ بھیج دیں", new: "client ko budget bhej den")]
        #expect(EarTestPlan.make(pairs: pairs, seed: 1).map(\.pair.id) == ["p3"])
    }

    @Test("Very short, very long and nearly empty ones are left out")
    func length() {
        let pairs = [Self.pair(1, seconds: 0.8), Self.pair(2, seconds: 20), Self.pair(3, old: "yes", new: "no no"), Self.pair(4)]
        #expect(EarTestPlan.make(pairs: pairs, seed: 1).map(\.pair.id) == ["p4"])
    }

    @Test("Each version is on each side equally often, and not in a pattern", arguments: 1...20)
    func sides(seed: UInt64) {
        let questions = EarTestPlan.make(pairs: (0..<30).map { Self.pair($0) }, seed: seed)
        #expect(questions.count == 30)
        #expect(abs(questions.count(where: \.newIsFirst) - 15) <= 1)
        #expect(questions.map(\.newIsFirst) != questions.indices.map { $0 % 2 == 0 } && questions.map(\.newIsFirst) != questions.indices.map { $0 % 2 == 1 })
        #expect(EarTestPlan.make(pairs: (0..<30).map { Self.pair($0) }, seed: seed) == questions, "The same after quitting half way")
    }

    @Test("No meeting has more than two among the first thirty")
    func spread() {
        let questions = EarTestPlan.make(pairs: (0..<80).map { Self.pair($0, meeting: $0 / 4) }, seed: 3)
        #expect(Dictionary(grouping: questions.prefix(30), by: \.pair.meeting).values.allSatisfy { $0.count <= 2 })
        #expect(questions.count == EarTestPlan.most)
    }

    @Test("The range for thirty answers is the one a textbook gives")
    func range() {
        let result = EarTestResult(Array(repeating: .new, count: 20) + Array(repeating: .old, count: 10))
        #expect(abs(result.preferred - 0.667) < 0.001 && abs(result.low - 0.488) < 0.001 && abs(result.high - 0.808) < 0.001)
    }

    @Test("It is decided only when it cannot well be luck", arguments: [
        (21, 9, 0, EarTestResult.Verdict.new), (20, 10, 0, .more), (9, 21, 0, .old), (10, 20, 0, .more), (32, 18, 0, .new), (31, 19, 0, .same), (25, 25, 0, .same),
        // "Both are fine" says nothing about which is better.
        (21, 9, 15, .new), (5, 0, 30, .more), (0, 0, 50, .same), (3, 0, 0, .more),
    ])
    func verdict(new: Int, old: Int, both: Int, expected: EarTestResult.Verdict) {
        let answers = Array(repeating: EarAnswer.new, count: new) + Array(repeating: .old, count: old) + Array(repeating: .bothFine, count: both)
        #expect(EarTestResult(answers).verdict == expected)
    }

    @Test("How often both were wrong is kept, because it is what is left to do")
    func bothWrong() {
        #expect(EarTestResult([.new, .old, .bothWrong, .bothWrong]).bothWrong == 0.5)
        #expect(EarTestResult([]).bothWrong == 0 && EarTestResult([]).verdict == .more)
    }

    @Test("Two versions that cut a meeting differently are compared over stretches both have whole")
    func stretches() {
        let old: [EarTestPlan.Heard] = [(0, 2, "a"), (2.2, 5, "b"), (6, 7, "c"), (9, 11, "d")]
        let new: [EarTestPlan.Heard] = [(0.1, 5.1, "A B"), (6, 7.2, "C"), (12, 14, "E")]
        let found = EarTestPlan.stretches(old: old, new: new)
        #expect(found.map(\.old) == ["a b", "c", "d", ""] && found.map(\.new) == ["A B", "C", "", "E"])
        #expect(found[0].start == 0 && found[0].end == 5.1)
    }

    @Test("Quitting half way keeps the answers")
    func resumes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pairs = (0..<12).map { Self.pair($0) }
        try JSONEncoder().encode(EarRound(name: "r1", pairs: pairs)).write(to: folder.appendingPathComponent("round.json"))
        var test = try #require(EarTest.open(folder))
        let first = try #require(test.next)
        try test.answer(.first); try test.answer(.bothWrong)
        let again = try #require(EarTest.open(folder))
        #expect(again.answered == 2 && again.next == test.next && again.next?.pair.id != first.pair.id)
        #expect(again.result.bothWrong == 0.5)
        #expect(EarTest.open(folder.appendingPathComponent("none")) == nil)
    }
}
