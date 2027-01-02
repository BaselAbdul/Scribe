import Testing
@testable import ScribeCore

/// Three alphabets, one spelling, so that a choice is between words and not between letters.
@Suite("RomanLetters")
struct RomanLettersTests {

    @Test("Hindi letters as people type them", arguments: [
        ("करना", "karna"), ("समझना", "samajhna"), ("मुझे", "mujhe"), ("बहुत", "bahut"), ("दिखाना", "dikhana"), ("ज़रूरी", "zaruri"), ("हूँ", "hun"), ("और", "aur"), ("नहीं", "nahin"),
        ("मंगलवार", "mangalvar"), ("meeting में demo", "meeting mein demo"),
    ])
    func hindi(text: String, expected: String) { #expect(RomanLetters.write(text) == expected) }

    @Test("Urdu letters, whose short vowels are not written", arguments: [
        ("میں کل بھیج دوں گا", "main kal bhej dun ga"), ("نہیں", "nahin"), ("یہ کام ہے", "ye kam hai"), ("کر دیا", "kar diya"),
    ])
    func urdu(text: String, expected: String) { #expect(RomanLetters.write(text) == expected) }

    @Test("A word that sounds the same in the other reading is spelled the same")
    func alike() {
        #expect(RomanLetters.write("میٹنگ کو", like: "meeting ko") == "meeting ko")
        #expect(RomanLetters.write("سرور کا بجٹ", like: "server ka budget") == "server ka budget")
    }

    /// Found in the first picture of the ear test: each reading had taken over the worst
    /// spelling of the other, and both looked silly.
    @Test("Vowels that were written are never given up for ones that were guessed")
    func bestSpelling() {
        #expect(RomanLetters.write("उनका जवाब सोमवार को", like: "ان کا جواب سوموار کو") == "unka javab somvar ko")
        #expect(RomanLetters.write("ان کا جواب سوموار کو", like: "उनका जवाब सोमवार को") == "unka javab somvar ko")
    }

    @Test("Words that Urdu writes in two and Hindi in one come out as one")
    func joined() {
        #expect(RomanLetters.write("کلائنٹ کو بھیج دیں گے", like: "client को भेज देंगे") == "client ko bhej denge")
        #expect(RomanLetters.write("میں کروں گا") == "main karun ga")
    }

    @Test("Different words stay different, and nothing is left in another alphabet")
    func different() {
        let old = RomanLetters.write("وہ کی بات", like: "woh का baat")
        #expect(old.contains("ki") && !old.contains("ka "))
        let all = RomanLetters.write("ٹھیک ہے، शुक्रिया! 40%")
        #expect(all.unicodeScalars.allSatisfy { $0.isASCII })
    }

    @Test("Capitals and full stops are not clues")
    func plain() { #expect(RomanLetters.write("Okay, we ship on Monday. ठीक है।") == "okay we ship on monday thik hai") }
}
