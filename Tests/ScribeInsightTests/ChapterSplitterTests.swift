import Foundation
import Testing
@testable import ScribeInsight

/// A meeting is too long to read in one go, and nothing may fall between the parts.
@Suite("ChapterSplitter")
struct ChapterSplitterTests {

    static func random(_ seed: Int, lines count: Int) -> [EvidenceLine] {
        var state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 1
        func roll(_ top: Double) -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(UInt64(1) << 31) * top
        }
        var clock = 0.0
        return (0..<count).map { _ in
            let start = clock + roll(3), end = start + 1 + roll(9)
            clock = end
            return EvidenceLine(id: UUID(), text: String(repeating: roll(1) < 0.5 ? "word " : "لفظ ", count: 3 + Int(roll(30))),
                                start: start, end: end, origin: roll(1) < 0.1 ? .screen : .speech)
        }
    }

    @Test("Every line is in some chapter, in order, and no chapter is too big", arguments: 0..<100)
    func nothingIsLost(seed: Int) {
        let lines = Self.random(seed, lines: 5 + seed * 4)
        let chapters = ChapterSplitter.split(lines: lines, targetTokens: 1_500)
        #expect(Set(chapters.flatMap(\.lines).map(\.id)) == Set(lines.map(\.id)))
        for chapter in chapters {
            #expect(!chapter.lines.isEmpty)
            #expect(chapter.lines.map(\.start) == chapter.lines.map(\.start).sorted())
            #expect(chapter.tokens <= 1_650)
        }
    }

    @Test("Neighbouring chapters share a little, so nothing said at the join is lost")
    func overlap() {
        let chapters = ChapterSplitter.split(lines: Self.random(3, lines: 300), targetTokens: 1_500, overlap: 45)
        #expect(chapters.count > 3)
        for (a, b) in zip(chapters, chapters.dropFirst()) {
            #expect(!Set(a.lines.map(\.id)).isDisjoint(with: b.lines.map(\.id)))
        }
    }

    @Test("A meeting is cut at its longest pause")
    func cutsAtPauses() throws {
        var clock = 0.0
        let lines = (0..<100).map { index -> EvidenceLine in
            clock += index == 46 ? 20 : 0.5
            defer { clock += 4 }
            return EvidenceLine(id: UUID(), text: String(repeating: "word ", count: 12), start: clock, end: clock + 4, origin: .speech)
        }
        let first = try #require(ChapterSplitter.split(lines: lines, targetTokens: 50 * (TokenEstimate.count(lines[0].text) + TokenEstimate.perLine), overlap: 0).first)
        #expect(first.lines.count == 46)
    }

    @Test("A short meeting is one chapter, and an empty one is none")
    func small() {
        #expect(ChapterSplitter.split(lines: Self.random(1, lines: 3)).count == 1)
        #expect(ChapterSplitter.split(lines: []).isEmpty)
    }

    /// Too low and the end of a chapter would silently not be read.
    @Test("Tokens are never underestimated")
    func estimate() {
        #expect(TokenEstimate.count("We will ship the new build on Friday") >= 9)
        #expect(TokenEstimate.count("یہ فیصلہ کل تک ہو جائے گا") >= 15)
        #expect(TokenEstimate.count("") == 0)
    }
}
