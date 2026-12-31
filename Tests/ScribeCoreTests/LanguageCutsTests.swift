import Foundation
import Testing
@testable import ScribeCore

/// One language in each piece, however people mix them.
@Suite("LanguageCuts")
struct LanguageCutsTests {

    /// Windows of a second and a half, one every half second. E, H, or a dot for unknown.
    static func windows(_ pattern: String) -> [LanguageCuts.Window] {
        pattern.enumerated().map { index, letter in
            LanguageCuts.Window(start: Double(index) * 0.5, end: Double(index) * 0.5 + 1.5, family: letter == "E" ? .english : letter == "H" ? .hindustani : nil)
        }
    }

    @Test("Where the language changes there is a cut, and nowhere else", arguments: [
        ("EEEEEE", 0), ("EEEHHH", 1), ("HHHEEEHHH", 2), ("EEE..HHH", 1), ("......", 0), ("", 0),
        // One English word in an Urdu sentence, and one doubtful window.
        ("HHHEHHH", 0), ("HHH.E.HHH", 0), ("E.H.E.H", 0),
    ])
    func changes(_ pattern: String, _ count: Int) {
        #expect(LanguageCuts.changes(in: Self.windows(pattern)).count == count)
    }

    @Test("The cut is in the pause between the two, and nothing is lost")
    func place() {
        // Loud for 10 s, with a tenth of a second of quiet at 2.2.
        var loudness = [Float](repeating: -20, count: 500)
        for index in 108..<113 { loudness[index] = -60 }
        let piece = PlannedUtterance(start: 0, end: 5, speakerID: "a", source: .mixed)
        let cut = LanguageCuts.split(piece, windows: Self.windows("EEEHHHH"), loudness: loudness, hop: 0.02)
        #expect(cut.count == 2 && cut[0].start == 0 && cut[0].end == cut[1].start && cut[1].end == 5)
        #expect(abs(cut[0].end - 2.2) < 0.1, "\(cut[0].end)")
        #expect(cut.allSatisfy { $0.speakerID == "a" })
    }

    @Test("Halves meet in a pause near the middle, and a short piece has none")
    func halves() throws {
        var loudness = [Float](repeating: -20, count: 700)
        for index in 310..<320 { loudness[index] = -60 }
        let (first, second) = try #require(LanguageCuts.halves(PlannedUtterance(start: 0, end: 14, speakerID: nil, source: .mixed), loudness: loudness, hop: 0.02))
        #expect(first.start == 0 && first.end == second.start && second.end == 14 && abs(first.end - 6.3) < 0.1)
        #expect(LanguageCuts.halves(PlannedUtterance(start: 0, end: 5, speakerID: nil, source: .mixed), loudness: loudness, hop: 0.02) == nil)
        #expect(LanguageCuts.english(Self.windows("EEH."), in: 0...9).map { abs($0 - 0.667) < 0.01 } == true && LanguageCuts.english(Self.windows("..."), in: 0...9) == nil)
    }

    @Test("A piece in one language stays whole")
    func whole() {
        let piece = PlannedUtterance(start: 3, end: 9, speakerID: nil, source: .mixed)
        #expect(LanguageCuts.split(piece, windows: Self.windows("HHHHH"), loudness: [], hop: 0.02) == [piece])
    }
}
