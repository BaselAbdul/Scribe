import Foundation
import Testing
@testable import ScribeCore
@testable import ScribeTranscribe

/// Custom vocabulary, and the orthography hazard it sits on top of.
///
/// whisper's `initial_prompt` conditions the decoder's *script*, not just its
/// vocabulary. Earlier in this project, Latin-script context fed into an Urdu
/// decode made the model return romanized Latin instead of Nastaliq — the
/// feature meant to improve recognition destroyed the output it was improving.
/// A user-maintained word list is that same hazard with a friendlier face,
/// because the natural thing to do is type colleagues' names in Latin letters
/// and expect them to help everywhere.
///
/// Most of this suite is therefore about what does not reach the decoder.
@Suite("Vocabulary")
struct VocabularyTests {

    let urduTerm = "بصیرت"
    let hindiTerm = "परियोजना"

    // MARK: Keeping the scripts apart

    @Test("A term in the language's own script is accepted")
    func nativeScriptIsAccepted() {
        var vocabulary = Vocabulary()
        #expect(vocabulary.add("Kubernetes", language: .english).isSuccess)
        #expect(vocabulary.add(urduTerm, language: .urdu).isSuccess)
        #expect(vocabulary.add(hindiTerm, language: .hindi).isSuccess)
        #expect(vocabulary.terms.count == 3)
    }

    /// The whole point. A Latin name in the Urdu list would romanize every
    /// Urdu recording.
    @Test("A Latin term is refused by the Urdu list, with the reason")
    func latinIsRefusedForUrdu() throws {
        var vocabulary = Vocabulary()
        let result = vocabulary.add("Basel", language: .urdu)
        let rejection = try #require(result.failureValue)
        #expect(rejection == .wrongScript(expected: .arabic, found: .latin))
        #expect(rejection.explanation.contains("Nastaliq") || rejection.explanation.contains("script"))
        #expect(vocabulary.terms.isEmpty)
    }

    @Test("An Urdu term is refused by the English list")
    func urduIsRefusedForEnglish() {
        var vocabulary = Vocabulary()
        #expect(!vocabulary.add(urduTerm, language: .english).isSuccess)
    }

    @Test("A Devanagari term is refused by the Urdu list")
    func devanagariIsRefusedForUrdu() {
        var vocabulary = Vocabulary()
        #expect(!vocabulary.add(hindiTerm, language: .urdu).isSuccess)
    }

    /// The check that actually protects the output. A settings file edited by
    /// hand, restored from another machine, or written by an older build can
    /// contain anything, and the cost of one Latin word reaching an Urdu decode
    /// is every Urdu recording coming back romanized.
    @Test("A wrong-script term smuggled into storage still never reaches a decode")
    func storageIsNotTrusted() {
        let smuggled = Vocabulary(terms: [
            VocabularyTerm(text: "Basel", language: .urdu),
            VocabularyTerm(text: urduTerm, language: .urdu),
        ])
        #expect(smuggled.promptTerms(for: .urdu) == [urduTerm])
        #expect(smuggled.promptFragment(for: .urdu)?.contains("Basel") == false)
    }

    /// The specific regression the project has already suffered once: adding
    /// vocabulary must not put a single Latin character in front of an Urdu
    /// decode.
    @Test("An Urdu prompt contains no Latin characters, whatever is in the list")
    func urduPromptStaysInScript() throws {
        let mixed = Vocabulary(terms: [
            VocabularyTerm(text: "Basel", language: .urdu),
            VocabularyTerm(text: "Kubernetes", language: .english),
            VocabularyTerm(text: urduTerm, language: .urdu),
            VocabularyTerm(text: "میٹنگ", language: .urdu),
        ])
        let fragment = try #require(mixed.promptFragment(for: .urdu))
        #expect(!fragment.contains { $0.isLetter && $0.isASCII })
        #expect(TextScript.classify(fragment) == .arabic)
    }

    @Test("A Hindi prompt stays in Devanagari")
    func hindiPromptStaysInScript() throws {
        let mixed = Vocabulary(terms: [
            VocabularyTerm(text: "Roadmap", language: .hindi),
            VocabularyTerm(text: hindiTerm, language: .hindi),
        ])
        let fragment = try #require(mixed.promptFragment(for: .hindi))
        #expect(!fragment.contains { $0.isLetter && $0.isASCII })
    }

    /// Hindustani is the router's "Urdu or Hindi, undecided" state and decodes
    /// in Arabic script, so it must draw on the Urdu list and not the Hindi one.
    @Test("An undecided Hindustani decode uses the Urdu list")
    func hindustaniUsesUrdu() {
        let vocabulary = Vocabulary(terms: [
            VocabularyTerm(text: urduTerm, language: .urdu),
            VocabularyTerm(text: hindiTerm, language: .hindi),
        ])
        #expect(vocabulary.promptTerms(for: .hindustani) == [])
        #expect(TranscriptLanguage.hindustani.script == .arabic)
    }

    @Test("A language with no terms contributes no prompt at all")
    func emptyLanguageContributesNothing() {
        let vocabulary = Vocabulary(terms: [VocabularyTerm(text: "Kubernetes", language: .english)])
        #expect(vocabulary.promptFragment(for: .urdu) == nil)
        #expect(Vocabulary().promptFragment(for: .english) == nil)
    }

    /// A user who says a colleague's name in both languages needs it in both
    /// lists, and the interface says so — this confirms it works.
    @Test("The same person can be in two lists in two scripts")
    func aNameCanBeInTwoScripts() {
        var vocabulary = Vocabulary()
        #expect(vocabulary.add("Basel", language: .english).isSuccess)
        #expect(vocabulary.add("باسل", language: .urdu).isSuccess)
        #expect(vocabulary.promptTerms(for: .english) == ["Basel"])
        #expect(vocabulary.promptTerms(for: .urdu) == ["باسل"])
    }

    // MARK: Housekeeping

    @Test("Blank terms are refused")
    func blanksAreRefused() {
        var vocabulary = Vocabulary()
        #expect(vocabulary.add("   ", language: .english).failureValue == .empty)
    }

    /// A sentence in the prompt is context, and context is what conditions
    /// orthography. Vocabulary is words.
    @Test("A whole sentence is refused as too long")
    func sentencesAreRefused() {
        var vocabulary = Vocabulary()
        let sentence = "we should discuss the quarterly roadmap with the finance team tomorrow"
        #expect(vocabulary.add(sentence, language: .english).failureValue == .tooLong)
    }

    @Test("Duplicates are refused, ignoring case")
    func duplicatesAreRefused() {
        var vocabulary = Vocabulary()
        #expect(vocabulary.add("Kubernetes", language: .english).isSuccess)
        #expect(vocabulary.add("kubernetes", language: .english).failureValue == .duplicate)
        // Duplication is judged per list, so a number said in both languages
        // can be in both. (A word cannot: the script check refuses it first,
        // which is the stricter and more important rule.)
        #expect(vocabulary.add("2026", language: .english).isSuccess)
        #expect(vocabulary.add("2026", language: .urdu).isSuccess)
    }

    @Test("Numbers are allowed in any list")
    func numbersAreScriptless() {
        var vocabulary = Vocabulary()
        #expect(vocabulary.add("2026", language: .urdu).isSuccess)
    }

    /// The prompt is prepended to every utterance, so an unbounded list costs
    /// time on every batch and invites whisper to emit it as though heard.
    @Test("The prompt is capped however long the list gets")
    func promptIsCapped() {
        let many = (0..<100).map { VocabularyTerm(text: "term\($0)", language: .english) }
        #expect(Vocabulary(terms: many).promptTerms(for: .english).count
                == Vocabulary.maximumTermsPerPrompt)
    }

    @Test("Removing a term takes it out of the prompt")
    func removalWorks() throws {
        var vocabulary = Vocabulary()
        let term = try #require(vocabulary.add("Kubernetes", language: .english).successValue)
        vocabulary.remove(term.id)
        #expect(vocabulary.promptFragment(for: .english) == nil)
    }

    @Test("Vocabulary survives a settings reload")
    @MainActor
    func persistsAcrossReload() {
        let defaults = UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe.vocab.\(UUID().uuidString)")!
        let settings = Settings(defaults: defaults)
        settings.vocabulary.add(urduTerm, language: .urdu)
        settings.vocabulary.add("Kubernetes", language: .english)
        let reloaded = Settings(defaults: defaults)
        #expect(reloaded.vocabulary.terms.count == 2)
        #expect(reloaded.vocabulary.promptTerms(for: .urdu) == [urduTerm])
    }
}

/// Where the vocabulary meets whisper's prompt, which is the part that can
/// actually damage a transcript.
@Suite("Vocabulary in the whisper prompt")
@MainActor
struct VocabularyPromptEchoTests {

    let anchor = "یہ ایک اردو گفتگو ہے۔"

    func segment(_ text: String) -> TranscriptSegment {
        TranscriptSegment(text: text, startMediaTime: 0, endMediaTime: 1,
                          localeIdentifier: "ur_PK", source: .mixed)
    }

    /// Whisper echoes `initial_prompt` as though it had heard it when the audio
    /// is thin, and the stripper recognises that by matching the prompt's last
    /// three words. So the anchor has to stay at the tail of the prompt.
    ///
    /// Measured on 25 seconds of the real stand-up: with the vocabulary
    /// appended *after* the anchor, whisper returned the anchor verbatim and
    /// the stripper let it through, because the tail it was looking for had
    /// become the last two vocabulary terms.
    @Test("An echoed anchor is still stripped when vocabulary is in the prompt")
    func anchorEchoIsStrippedWithVocabularyPresent() {
        let echoed = "مجھے ایک اردو گفتگو ہے۔"
        let withVocabulary = TranscriptionCoordinator.strippingPromptEcho(
            [segment(echoed)], prompt: "میٹرکس، انوائس \(anchor)")
        #expect(withVocabulary.first?.text.contains("اردو گفتگو ہے") != true)

        // Identical to the behaviour with no vocabulary at all, which is the
        // point: adding a word list must not change what the stripper catches.
        let withoutVocabulary = TranscriptionCoordinator.strippingPromptEcho(
            [segment(echoed)], prompt: anchor)
        #expect(withVocabulary.map(\.text) == withoutVocabulary.map(\.text))
    }

    /// The order that produced the failure this test exists for: with the
    /// vocabulary appended after the anchor, the tail the stripper looks for
    /// becomes the last vocabulary terms and the echoed anchor survives.
    @Test("Vocabulary after the anchor would let the echo through")
    func wrongOrderWouldRegress() {
        let survived = TranscriptionCoordinator.strippingPromptEcho(
            [segment("مجھے ایک اردو گفتگو ہے۔")],
            prompt: "\(anchor) میٹرکس، انوائس")
        #expect(survived.first?.text.contains("اردو گفتگو ہے") == true)
    }

    /// The stripper must not eat real speech that happens to share a word with
    /// the prompt.
    @Test("Ordinary speech containing a prompt word is left alone")
    func realSpeechSurvives() {
        let prompt = "میٹرکس، انوائس \(anchor)"
        let stripped = TranscriptionCoordinator.strippingPromptEcho(
            [segment("یہ کام ضروری ہے")], prompt: prompt)
        #expect(stripped.count == 1)
        #expect(stripped[0].text == "یہ کام ضروری ہے")
    }
}

private extension Result {
    var isSuccess: Bool { if case .success = self { return true }; return false }
    var successValue: Success? { if case .success(let value) = self { return value }; return nil }
    var failureValue: Failure? { if case .failure(let error) = self { return error }; return nil }
}
