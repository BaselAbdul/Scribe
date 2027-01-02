import Foundation
import Testing
@testable import ScribeCore

/// The same words, written in three scripts, have to be recognisable as the same
/// words. That is what lets one recogniser check another.
@Suite("SoundSkeleton")
struct SoundSkeletonTests {

    static let urdu = "مجھے ایک ضروری بات کرنی ہے"
    static let hindi = "मुझे एक ज़रूरी बात करनी है"
    static let roman = "mujhe ek zaroori baat karni hai"

    /// Hindi writes both letters of a long sound, Urdu one of them: अच्छा, اچھا.
    @Test("A doubled letter is one sound", arguments: [("उम्मीद", "امید"), ("मुद्दत", "مدت"), ("बच्चा", "بچہ"), ("मदद", "مدد"), ("अच्छा", "اچھا"), ("पत्थर", "پتھر"), ("मक्खी", "مکھی"), ("इकट्ठा", "اکٹھا")])
    func doubled(hindi: String, urdu: String) { #expect(SoundSkeleton.wordKey(hindi) == SoundSkeleton.wordKey(urdu)) }

    @Test("One sentence has one skeleton in all three scripts", arguments: [urdu, hindi, roman])
    func sentenceMatchesAcrossScripts(text: String) {
        #expect(SoundSkeleton.make(text) == "mjkzrbtkrnh")
    }

    @Test("Single words match across scripts", arguments: [
        ("zaroori", "ضروری", "ज़रूरी", "zrr"),
        // Urdu writes both d's and never the vowel between them.
        ("madad", "مدد", "मदद", "mdd"),
        ("faisla", "فیصلہ", "फ़ैसला", "fsl"),
        // A final h is written but not heard.
        ("jagah", "جگہ", "जगह", "jg"),
        ("hai", "ہے", "है", "h"),
        // An aspirated p and an f are written with one letter in Hindi and two in
        // Urdu, and Hindi typists rarely mark which was meant.
        ("phir", "پھر", "फिर", "fr"),
        ("film", "فلم", "फिल्म", "flm"),
        ("larka", "لڑکا", "लड़का", "lrk"),
    ])
    func wordsMatchAcrossScripts(roman: String, urdu: String, hindi: String, key: String) {
        #expect([roman, urdu, hindi].map(SoundSkeleton.wordKey) == [key, key, key])
    }

    @Test("Nukta spelled as one character or two gives the same key")
    func nuktaFormsAgree() {
        #expect(SoundSkeleton.wordKey("\u{095B}रूरी") == SoundSkeleton.wordKey("\u{091C}\u{093C}रूरी"))
    }

    @Test("Different sentences do not corroborate each other")
    func differentSpeechDoesNotMatch() {
        #expect(!SoundSkeleton.corroborates(Self.urdu, "ye pustak bahut rochak hai"))
    }

    @Test("The same sentence in two scripts does")
    func sameSpeechMatches() {
        #expect(SoundSkeleton.corroborates(Self.urdu, Self.roman))
    }

    /// Yes and no are the two shortest things worth getting right.
    @Test("Short words need a much closer match")
    func shortWordsAreHeldToAHigherStandard() {
        #expect(!SoundSkeleton.corroborates("haan", "nahi"))
        #expect(SoundSkeleton.corroborates("nahi", "نہیں") == (SoundSkeleton.similarity(
            SoundSkeleton.make("nahi"), SoundSkeleton.make("نہیں")) >= SoundSkeleton.shortCorroboration))
    }

    @Test("Digits survive, in any script, with repeats kept")
    func digitsSurvive() {
        #expect(SoundSkeleton.make("40 lakh").contains("40"))
        #expect(SoundSkeleton.make("۴۰") == SoundSkeleton.make("40"))
        #expect(SoundSkeleton.make("४०") == SoundSkeleton.make("40"))
        #expect(SoundSkeleton.make("100") == "100")
    }

    @Test("A few words are found inside a longer line, in any script")
    func containment() {
        let line = SoundSkeleton.make(Self.urdu)
        #expect(SoundSkeleton.containment(of: SoundSkeleton.make("zaroori baat"), in: line) == 1)
        #expect(SoundSkeleton.containment(of: SoundSkeleton.make("presentation"), in: line) < 0.6)
        #expect(SoundSkeleton.containment(of: "", in: line) == 0)
        #expect(SoundSkeleton.containment(of: line, in: "") == 0)
    }

    @Test("Nothing to compare is not agreement")
    func emptyNeverMatches() {
        #expect(SoundSkeleton.similarity("", "abc") == 0)
        #expect(SoundSkeleton.similarity("", "") == 0)
        #expect(!SoundSkeleton.corroborates("...", "!!!"))
    }
}
