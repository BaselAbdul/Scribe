import Foundation
import Testing
@testable import ScribeCore

/// Capitals and full stops. Never a different word.
@Suite("Sentences")
struct SentencesTests {

    @Test("By rule, when nobody else has written it", arguments: [
        ("sorry for the noise i am in a cafe", "Sorry for the noise I am in a cafe."),
        ("who is going to send it to the lawyer", "Who is going to send it to the lawyer?"),
        ("can we ship on friday", "Can we ship on friday?"), ("okay", "Okay."), ("i'll do it।", "I'll do it."),
        ("do it on monday", "Do it on monday."),
        ("مجھے client کو email بھیجنا ہے", "مجھے client کو email بھیجنا ہے۔"), ("کیا آپ کل آ رہے ہیں", "کیا آپ کل آ رہے ہیں؟"),
        ("मुझे client से बात करनी है", "मुझे client से बात करनी है।"), ("is it done?", "Is it done?"), ("", ""), ("  ", ""),
    ])
    func rules(text: String, expected: String) { #expect(Sentences.tidy(text) == expected) }

    @Test("As another listener wrote the same words")
    func copied() {
        #expect(Sentences.tidy("okay so on monday rishi sends it we wait and then who tells imran", like: "Okay, so on Monday Rishi sends it. We wait. And then, who tells Imran?")
                == "Okay, so on Monday Rishi sends it. We wait. And then, who tells Imran?")
        // Where it heard something else, nothing is taken from it.
        #expect(Sentences.tidy("the old one ended after six months", like: "The whole Loan, ended. After six months!") == "The old one ended. After six months!")
        #expect(Sentences.tidy("جی میں آج بتا دوں گا آپ کب آئیں گے", like: "جی، میں آج بتا دوں گا۔ آپ کب آئیں گے؟") == "جی، میں آج بتا دوں گا۔ آپ کب آئیں گے؟")
    }

    @Test("Names and terms as the user writes them")
    func names() { #expect(Sentences.tidy("ask imran about kubernetes", names: ["Imran", "Kubernetes"]) == "Ask Imran about Kubernetes.") }

    /// The one promise this makes.
    @Test("Every word is the same as before, letter for letter but for capitals", arguments: [
        "okay so on monday rishi sends it", "मुझे client से बात करनी है", "مجھے 40% budget چاہیے", "i don't know i'm not sure it's 3.5 or 4", "a b c d e f g",
    ])
    func sameWords(text: String) {
        func letters(_ text: String) -> [String] { text.lowercased().split(whereSeparator: \.isWhitespace).map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".,?!।۔،؟:;")) }.filter { !$0.isEmpty } }
        for other in ["", "Totally. Different, words? HERE!", text.uppercased() + "!", "Okay, so. On MONDAY: rishi; sends — it"] {
            #expect(letters(Sentences.tidy(text, like: other)) == letters(text))
        }
    }
}
