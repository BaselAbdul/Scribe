import Testing
@testable import ScribeCore

/// Three listeners, one sentence. A word changes only when the two others agree on another.
@Suite("WordVote")
struct WordVoteTests {
    static func vote(_ first: String, _ second: String, _ third: String) -> String {
        func words(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }
        return WordVote.settle(words(first), words(second), words(third)).joined(separator: " ")
    }

    @Test("Two against one")
    func replaces() {
        #expect(Self.vote("दूसरी की मुद्रा एक साल है", "دوسری کی مدت ایک سال ہے", "دوسری کی مدت ایک سال ہے") == "दूसरी की مدت एक साल है")
        #expect(Self.vote("अगली nurses मंगलवार को", "اگلی نشست منگلوار کو", "اگلی نشست منگلوار کو") == "अगली نشست मंगलवार को")
    }

    @Test("One against one changes nothing")
    func keeps() {
        #expect(Self.vote("we ship on monday", "वी शिप ऑन संडे", "we ship on monday") == "we ship on monday")
        #expect(Self.vote("हमें demo दिखाना चाहिए", "ہمیں دیمو دکھانا چاہیے", "ہمیں ڈیمو دکھانا چاہیے") == "हमें demo दिखाना चाहिए")
        #expect(Self.vote("मुद्रा एक साल", "مدت ایک سال", "مدد ایک سال") == "मुद्रा एक साल")
    }

    /// Urdu letters make کلائنٹ of "client", twice, and that is not two against one.
    @Test("English stays English when the others heard the same word in their own letters")
    func english() {
        #expect(Self.vote("मैं client को design दूँगा", "میں کلائنٹ کو ڈیزائن دوں گا", "میں کلائنٹ کو ڈیزائن دوں گا") == "मैं client को design दूँगा")
        #expect(Self.vote("budget और server check करो", "بجٹ اور سرور چیک کرو", "بجٹ اور سرور چیک کرو") == "budget और server check करो")
    }

    @Test("A word both others heard is put in")
    func inserts() {
        #expect(Self.vote("मैं कल तक दूँगा", "میں کل تک اطلاع دوں گا", "میں کل تک اطلاع دوں گا") == "मैं कल तक اطلاع दूँगा")
    }

    @Test("A third listener is asked only where it could change something")
    func disputed() {
        #expect(!WordVote.isDisputed("मैं client को कल दूँगा", by: "میں کلائنٹ کو کل دوں گا"))
        #expect(WordVote.isDisputed("दूसरी की मुद्रा एक साल", by: "دوسری کی مدت ایک سال"))
        #expect(WordVote.isDisputed("मैं कल दूँगा", by: "میں کل اطلاع دوں گا"))
    }

    @Test("With nobody else there is nothing to settle")
    func alone() {
        #expect(Self.vote("we ship on monday", "", "") == "we ship on monday")
        #expect(Self.vote("we ship on monday", "", "we shipped sunday") == "we ship on monday")
        #expect(Self.vote("", "ठीक है", "ٹھیک ہے") == "")
    }
}
