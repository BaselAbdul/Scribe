import Foundation
import Testing
@testable import ScribeCore

/// What was said, and not a translation of it.
@Suite("ReadingScore")
struct ReadingScoreTests {

    /// Certainty and likelihood as they were measured.
    @Test("What was really said wins, in either language", arguments: [
        // Urdu, which the large model took for English and translated.
        ("The client wants an answer today", 0.55, "کلائنٹ آج ہی جواب چاہتا ہے", 0.80, 0.7, "client odd he jawab chata hey", false),
        // English with an accent, which the small detector took for Urdu.
        ("We have to finish the report today", 0.86, "وی ہیو ٹو فنش دی رپورٹ", 0.79, 0.7, "we have to finish the report to day", true),
        // Nothing else heard it. Then it is up to the certainty and the ear.
        ("I will talk to them today", 0.53, "میں ان سے آج بات کروں گا", 0.94, 0.5, "", false),
        ("Please approve the budget", 0.90, "پلیز اپروو دا بجٹ", 0.88, 0.7, "", true),
    ])
    func choice(_ english: String, _ sureOfEnglish: Double, _ urdu: String, _ sureOfUrdu: Double, _ ear: Double, _ other: String, _ isEnglish: Bool) {
        let sound = SoundSkeleton.make(other)
        let a = ReadingScore.of(english, confidence: [sureOfEnglish], language: ear, seconds: 3, other: sound), b = ReadingScore.of(urdu, confidence: [sureOfUrdu], language: 1 - ear, seconds: 3, other: sound)
        #expect((a > b) == isEnglish, "\(a) and \(b)")
    }

    @Test("Three words for a quarter of a minute do not win by being certain")
    func thin() {
        let few = ReadingScore.of("اچھا جی", confidence: [0.93], language: 0.5, seconds: 15, other: ""), many = ReadingScore.of("we went through the numbers and then the client asked for a new date for the whole launch", confidence: [0.7], language: 0.5, seconds: 15, other: "")
        #expect(many > few)
    }
}
