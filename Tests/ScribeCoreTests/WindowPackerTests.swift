import Foundation
import Testing
@testable import ScribeCore
@testable import ScribeTranscribe

/// Short pieces go into one window together, and every word comes back to its piece.
@Suite("WindowPacker")
struct WindowPackerTests {

    static func heard(_ text: String) -> Heard { Heard(words: text.split(separator: " ").map { HeardWord(text: String($0), probability: 0.9) }) }
    static func cut(_ text: String, _ count: Int) -> [String]? { WindowPacker.cut(heard(text), into: count).map { $0.map { $0.map(\.text).joined(separator: " ") } } }

    @Test("No window is longer than it may be, and every piece is in one")
    func limits() {
        let lengths = [31] + (0..<200).map { [0.5, 1.2, 3, 7, 11][$0 % 5] }
        let windows = WindowPacker.pack(lengths, marker: 1.1)
        #expect(windows.flatMap { $0 } == Array(lengths.indices))
        #expect(windows.allSatisfy { $0.count == 1 || $0.reduce(-1.1) { $0 + lengths[$1] + 1.1 } <= 27 })
        #expect(windows.count < 60)
    }

    @Test("The sound is the pieces with the marker between them")
    func sound() {
        let sound = WindowPacker.sound(of: [[1, 1], [2]], marker: [9, 9, 9])
        #expect(sound == [1, 1, 9, 9, 9, 2])
    }

    @Test("It is cut where the marker was heard, however it was spelled", arguments: ["pineapple", "Pineapple,", "pine apple", "पाइनएप्पल", "पाइनऐपल", "पाइन एप्पल", "फाइनेपल", "پائن ایپل"])
    func cuts(marker: String) {
        #expect(Self.cut("we ship on monday \(marker) ठीक है \(marker) who is going", 3) == ["we ship on monday", "ठीक है", "who is going"])
    }

    @Test("A piece in which nothing was heard comes back empty and in its place")
    func empty() {
        #expect(Self.cut("we ship pineapple pineapple who is going", 3) == ["we ship", "", "who is going"])
        #expect(Self.cut("pineapple who is going", 2) == ["", "who is going"])
    }

    /// Somebody's words in somebody else's mouth is the one mistake that must not happen.
    @Test("With a marker too few or too many it does not guess")
    func refuses() {
        #expect(Self.cut("we ship on monday ठीक है pineapple who is going", 3) == nil)
        #expect(Self.cut("I had a pineapple for lunch pineapple ठीक है", 2) == nil)
        #expect(Self.cut("we ship the final plan to the people", 2) == nil)
        #expect(Self.cut("we ship", 1) == ["we ship"])
    }
}
