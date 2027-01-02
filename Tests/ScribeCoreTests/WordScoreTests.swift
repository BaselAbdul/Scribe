import Foundation
import Testing
@testable import ScribeCore

/// The measuring stick. If this is wrong, every later claim of improvement is.
@Suite("WordScore")
struct WordScoreTests {

    @Test("Capitals and punctuation are not errors")
    func formattingIsIgnored() {
        #expect(Scoring.words(reference: "ship it on friday", heard: "Ship it, on Friday.").errorRate == 0)
    }

    @Test("A dropped word is missing")
    func missing() {
        let score = Scoring.words(reference: "ship it on friday", heard: "ship it friday")
        #expect(score.missing == 1 && score.substituted == 0 && score.invented == 0)
        #expect(score.errorRate == 0.25)
    }

    @Test("An added word is invented")
    func invented() {
        let score = Scoring.words(reference: "ship it", heard: "ship it now")
        #expect(score.invented == 1 && score.missing == 0)
    }

    @Test("Writing Urdu in another script is not an error")
    func scriptIsNotAnError() {
        #expect(Scoring.words(reference: "یہ ضروری ہے", heard: "ye zaroori hai").errorRate == 0)
        #expect(Scoring.words(reference: "یہ ضروری ہے", heard: "यह ज़रूरी है").errorRate == 0)
    }

    /// One recogniser writes Urdu letters and was forgiven its spelling. Another writes Hindi
    /// letters, as the truth does, and a dot missing under one of them was a wrong word. So
    /// the better ear came out as the worse one.
    @Test("Spelling in Hindi letters is forgiven as it is in Urdu ones")
    func sameRuleForAll() {
        for heard in ["तनख़्वाह ज़रूरी है", "तनख्वाह जरूरी है", "تنخواہ ضروری ہے"] { #expect(Scoring.words(reference: "तनख़्वाह ज़रूरी है", heard: heard).errorRate == 0, "\(heard)") }
        #expect(Scoring.words(reference: "तनख़्वाह ज़रूरी है", heard: "तनहा ज़रूरी है").substituted == 1)
    }

    @Test("Where a word is split is spelling too")
    func splits() {
        #expect(Scoring.words(reference: "उनको लिख कर दूँगा", heard: "ان کو لکھ کر دوں گا").errorRate == 0)
        #expect(Scoring.words(reference: "ان کو", heard: "उनको").errorRate == 0)
        #expect(Scoring.words(reference: "the work place", heard: "the workplace").errorRate == 0)
        #expect(Scoring.words(reference: "ان کو کل", heard: "उनको").missing == 1)
    }

    @Test("Two Urdu keyboards spell one word two ways")
    func letterFormsAreEqual() {
        #expect(Scoring.words(reference: "یہ کل", heard: "يه كل").errorRate == 0)
    }

    /// Sound-alikes are forgiven between scripts only. Within one script a
    /// similar word is simply the wrong word.
    @Test("A wrong number is wrong")
    func wrongNumber() {
        let score = Scoring.words(reference: "forty people", heard: "fourteen people")
        #expect(score.substituted == 1)
        #expect(Scoring.words(reference: "bat", heard: "but").substituted == 1)
    }

    @Test("Silence and noise are counted, not divided by")
    func emptySides() {
        #expect(Scoring.words(reference: "ship it", heard: "").missing == 2)
        let noise = Scoring.words(reference: "", heard: "thanks for watching")
        #expect(noise.invented == 3)
        #expect(noise.errorRate.isFinite)
        #expect(Scoring.words(reference: "", heard: "").errorRate == 0)
    }

    @Test("Scores add up across clips by words, not by averaging rates")
    func scoresCombine() {
        let total = Scoring.words(reference: "a b c d", heard: "a b c") + Scoring.words(reference: "x", heard: "y")
        #expect(total.referenceWords == 5)
        #expect(total.errorRate == 0.4)
    }

    // MARK: Speakers

    @Test("Labels do not have to match, only who is who")
    func labelsAreMatched() {
        #expect(Scoring.speakerError(reference: [(0...10, "A"), (10...20, "B")],
                                     heard: [(0...10, "x"), (10...20, "y")]) == 0)
    }

    @Test("Two people taken for one is half wrong")
    func mergedSpeakers() {
        #expect(Scoring.speakerError(reference: [(0...10, "A"), (10...20, "B")],
                                     heard: [(0...20, "x")]) == 0.5)
    }

    @Test("One person split in two is wrong for the smaller part")
    func splitSpeaker() {
        #expect(Scoring.speakerError(reference: [(0...20, "A")],
                                     heard: [(0...15, "x"), (15...20, "y")]) == 0.25)
    }

    /// Matching each person to their best label in turn gives the wrong answer
    /// here, so the matching has to consider everybody at once.
    @Test("The best overall matching is used, not the first good one")
    func matchingIsGlobal() {
        let error = Scoring.speakerError(
            reference: [(0...10, "A"), (10...19, "A"), (20...30, "B")],
            heard: [(0...10, "x"), (10...19, "y"), (20...30, "x")])
        #expect(abs(error - 10.0 / 29.0) < 0.001)
    }

    @Test("Nobody labelled at all is entirely wrong, and nothing to label is not")
    func emptySpeakers() {
        #expect(Scoring.speakerError(reference: [(0...10, "A")], heard: []) == 1)
        #expect(Scoring.speakerError(reference: [], heard: [(0...10, "x")]) == 0)
    }
}
