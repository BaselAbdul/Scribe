import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight

/// Is this really what was said?
@Suite("EvidenceMatcher")
struct EvidenceMatcherTests {

    static let texts = [
        "We will ship the new build on Friday, the 14th.",
        "یہ فیصلہ کل تک ہو جائے گا۔",
        "हम इसे मंगलवार तक भेज देंगे",
        "I will not approve the 40 thousand budget.",
        "We should, um, move the whole customer launch to Friday because Ravi needs forty more hours of testing",
    ]
    static let lines = texts.enumerated().map { index, text in
        EvidenceLine(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index)")!, text: text,
                     start: Double(index) * 5, end: Double(index) * 5 + 4, origin: .speech)
    }

    @Test("What was said is found", arguments: [
        ("ship the new build on Friday", [0]),
        ("SHIP the new build, on friday", [0]),
        ("يہ فيصلہ كل تک ہو جائے گا", [1]),
        ("इसे मंगलवार तक भेज देंगे", [2]),
        ("Friday the 14th یہ فیصلہ کل", [0, 1]),
        ("We should move the whole customer launch to Friday", [4]),
    ])
    func found(quote: String, expected: [Int]) throws {
        let evidence = try #require(EvidenceMatcher.match(quote: quote, in: Self.lines))
        #expect(evidence.lineIDs == expected.map { Self.lines[$0].id })
        #expect(evidence.start == Self.lines[expected.first!].start)
        #expect(evidence.end == Self.lines[expected.last!].end)
    }

    @Test("What was not said is refused", arguments: [
        "on Friday the 15th",                                                // number changed
        "approve the 50 thousand budget",                                    // number changed
        "I will approve the 40 thousand budget",                             // "not" dropped
        "Sana agreed to own the rollout plan",                               // invented
        "on Friday",                                                         // too short to prove anything
        "move the whole customer launch to Monday because Ravi needs",       // day changed
        "launch to Friday because Sana needs forty more hours",              // name changed
        "because Ravi needs fifty more hours of testing",                    // number word changed
        "because Ravi needs more hours of testing",                          // number word dropped
        "", "   ", "... , !",
    ])
    func refused(quote: String) {
        #expect(EvidenceMatcher.match(quote: quote, in: Self.lines) == nil)
    }

    @Test("The quote kept is what was said, not what the model typed")
    func keepsTheOriginal() {
        #expect(EvidenceMatcher.match(quote: "SHIP the NEW build on friday", in: Self.lines)?.quote
                == "ship the new build on Friday")
    }

    @Test("A sentence cannot be stitched together from far apart")
    func limits() {
        func line(_ text: String, _ start: Double, _ origin: Evidence.Origin = .speech) -> EvidenceLine {
            EvidenceLine(id: UUID(), text: text, start: start, end: start + 2, origin: origin)
        }
        #expect(EvidenceMatcher.match(quote: "we ship it Friday", in: [line("we ship", 0), line("it Friday", 90)]) == nil)
        #expect(EvidenceMatcher.match(quote: "one plan two plan three plan four plan",
                                      in: (0..<4).map { line(["one plan", "two plan", "three plan", "four plan"][$0], Double($0)) }) == nil)
        // A slide is not something somebody said.
        #expect(EvidenceMatcher.match(quote: "we ship it Friday", in: [line("we ship", 0), line("it Friday", 1, .screen)]) == nil)
        #expect(EvidenceMatcher.match(quote: "budget is forty lakh", in: [line("Budget is forty lakh", 1, .screen)])?.origin == .screen)
    }

    /// A recogniser can write forty seconds as one line. Every quote from it used to be
    /// refused, and the meeting was then said to have decided nothing.
    @Test("One long line is one place, however long it lasted")
    func oneLongLine() {
        let long = EvidenceLine(id: UUID(), text: "so we agreed to ship the new build on Friday", start: 10, end: 51, origin: .speech)
        #expect(EvidenceMatcher.match(quote: "ship the new build on Friday", in: [long])?.lineIDs == [long.id])
        // Over several lines the limit stands.
        let apart = [EvidenceLine(id: UUID(), text: "we ship", start: 0, end: 20, origin: .speech), EvidenceLine(id: UUID(), text: "it Friday", start: 20, end: 41, origin: .speech)]
        #expect(EvidenceMatcher.match(quote: "we ship it Friday", in: apart) == nil)
    }

    @Test("The earliest place it was said is the one shown")
    func firstMatchWins() {
        let twice = [Self.lines[0], Self.lines[4], EvidenceLine(id: UUID(), text: Self.texts[0], start: 90, end: 94, origin: .speech)]
        #expect(EvidenceMatcher.match(quote: "ship the new build", in: twice)?.start == 0)
    }
}
