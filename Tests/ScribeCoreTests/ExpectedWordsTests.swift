import Testing
@testable import ScribeCore
@testable import ScribeTranscribe

/// What a meeting is likely to contain, and how gently it is pushed that way.
@Suite("ExpectedWords")
struct ExpectedWordsTests {

    @Test("A name on a slide is expected, and a button is not")
    func screen() {
        let words = ExpectedWords.gather(screen: ["Dashboard · Settings · Inbox · Calendar\nDeploy Kubernetes to GitHub by Friday\nSave Changes · Cancel · Export", "Owner: Faisal Karim, Lahore"])
        for wanted in ["Kubernetes", "GitHub", "Faisal", "Lahore"] { #expect(words.terms.contains(wanted), "\(wanted)") }
        for common in ["Dashboard", "Settings", "Inbox", "Calendar", "Save", "Changes", "Cancel", "Export", "Friday", "Deploy", "Owner"] { #expect(!words.terms.contains(common), "\(common)") }
    }

    @Test("What the user wrote comes before what was only seen, and a hundred is enough")
    func order() {
        let words = ExpectedWords.gather(corrections: ["Zainab"], vocabulary: ["Acme Cloud"], attendees: ["Rishi Mehta"], screen: [(0..<300).map { "Xq\($0)Term" }.joined(separator: " ")])
        #expect(words.terms.count == ExpectedWords.most)
        #expect(Array(words.terms.prefix(4)) == ["Zainab", "Acme Cloud", "Rishi", "Mehta"])
    }

    @Test("The same word twice is one word, and an address is not a word")
    func clean() {
        let words = ExpectedWords.gather(vocabulary: ["Imran", "imran"], attendees: ["someone@example.com", "Imran Ali"], screen: ["https://Example.com/Path Imran"])
        #expect(words.terms == ["Imran", "Ali"])
    }

    @Test("A correction teaches the name in it, and not the rest")
    func learns() {
        #expect(ExpectedWords.learned(from: "ask in run about cube and eighties", to: "Ask Imran about Kubernetes") == ["Imran", "Kubernetes"])
        #expect(ExpectedWords.learned(from: "Imran will do it", to: "Imran will do it on Monday").isEmpty)
    }

    @Test("A word that was begun is helped to its end, and the beginning only a little")
    func nudges() {
        let nudge = MixedListener.Nudge(paths: [[5, 6, 7], [5, 9], [8]])
        func added(after tokens: [Int32]) -> [Float] {
            var odds = [Float](repeating: 0, count: 10)
            odds.withUnsafeMutableBufferPointer { nudge.add(to: $0.baseAddress!, after: tokens) }
            return odds
        }
        let start = added(after: [1, 2])
        #expect(start[5] == MixedListener.Nudge.first && start[8] == MixedListener.Nudge.first && start[6] == 0)
        let begun = added(after: [1, 5])
        #expect(begun[6] == MixedListener.Nudge.next && begun[9] == MixedListener.Nudge.next && begun[7] == 0)
        #expect(added(after: [5, 6])[7] == MixedListener.Nudge.next)
        #expect(MixedListener.Nudge.first < MixedListener.Nudge.next && MixedListener.Nudge.next < 5)
    }
}
