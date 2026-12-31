import Foundation

/// A word the recogniser keeps getting wrong: a colleague's name, a product, a
/// piece of in-house jargon.
public struct VocabularyTerm: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var text: String
    /// Which language this term belongs to. Not optional, and not inferred at
    /// the point of use — see `Vocabulary` for why this is the whole design.
    public var language: TranscriptLanguage

    public init(id: UUID = UUID(), text: String, language: TranscriptLanguage) {
        self.id = id
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.language = language
    }
}

/// Terms the user maintains to improve recognition, kept strictly apart by
/// language and script.
///
/// **The reason this type is shaped the way it is.** whisper's `initial_prompt`
/// does not merely suggest vocabulary; it conditions the decoder's
/// *orthography*. Earlier in this project, feeding Latin-script context into an
/// Urdu decode made the model return romanized Latin instead of Nastaliq — the
/// feature meant to improve recognition destroyed the output it was improving.
/// The existing anchor handling guards against this by checking that carried
/// context is genuinely in the target language's script before using it.
///
/// A user-maintained vocabulary is the same hazard with a friendlier face: the
/// natural thing for someone to do is type their colleagues' names in Latin
/// letters and expect them to help everywhere. If those names reached an Urdu
/// decode, every Urdu recording would come back romanized.
///
/// So terms are stored per language, validated against that language's script
/// on the way in, and filtered again on the way out. A term whose script does
/// not match its language is not silently dropped either — it is reported, so
/// the user finds out at the point of typing rather than by discovering three
/// weeks of mangled transcripts.
public struct Vocabulary: Codable, Sendable, Equatable {

    public var terms: [VocabularyTerm]

    public init(terms: [VocabularyTerm] = []) {
        self.terms = terms
    }

    public var isEmpty: Bool { terms.isEmpty }

    /// Why a term cannot be stored under a language.
    public enum Rejection: Error, Equatable, Sendable {
        case empty
        case tooLong
        case duplicate
        /// The one that matters.
        case wrongScript(expected: TextScript, found: TextScript)

        public var explanation: String {
            switch self {
            case .empty:
                return "Enter a word or phrase."
            case .tooLong:
                return "That is too long to be a vocabulary term. Add the distinctive word "
                    + "rather than the whole sentence."
            case .duplicate:
                return "That term is already in this list."
            case .wrongScript(let expected, let found):
                return "This term is written in \(found.displayName) but the list is for "
                    + "\(expected.displayName). Vocabulary has to be in the language's own "
                    + "script — mixing scripts makes the recogniser write the whole "
                    + "recording in the wrong one. Add it to the matching language's list "
                    + "instead."
            }
        }
    }

    /// Longest term accepted. A whole sentence in the prompt is context, not
    /// vocabulary, and context is what conditions orthography.
    public static let maximumTermLength = 48
    /// Most terms fed to a decode for one language.
    ///
    /// A cap rather than everything the user typed, because the prompt is
    /// prepended to every utterance: a long one costs time on every batch and,
    /// worse, whisper will happily emit an over-long prompt as though it had
    /// heard it.
    public static let maximumTermsPerPrompt = 24

    /// Whether a term may join a language's list, and why not if it may not.
    public func rejection(for text: String, language: TranscriptLanguage) -> Rejection? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard trimmed.count <= Self.maximumTermLength else { return .tooLong }
        if terms.contains(where: {
            $0.language == language
            && $0.text.compare(trimmed, options: .caseInsensitive) == .orderedSame
        }) { return .duplicate }
        let script = TextScript.classify(trimmed)
        // `.unknown` is what a bare number or a punctuation-only string
        // classifies as. Harmless in any script, so it is allowed through
        // rather than rejected on a technicality.
        guard script != .unknown, script != language.script else { return nil }
        return .wrongScript(expected: language.script, found: script)
    }

    /// Adds a term, or explains why not.
    @discardableResult
    public mutating func add(_ text: String,
                             language: TranscriptLanguage) -> Result<VocabularyTerm, Rejection> {
        if let rejection = rejection(for: text, language: language) {
            return .failure(rejection)
        }
        let term = VocabularyTerm(text: text, language: language)
        terms.append(term)
        return .success(term)
    }

    public mutating func remove(_ id: UUID) {
        terms.removeAll { $0.id == id }
    }

    public func terms(for language: TranscriptLanguage) -> [VocabularyTerm] {
        terms.filter { $0.language == language }
    }

    /// The terms safe to put in front of a decode in this language.
    ///
    /// Filtered by script a second time, on purpose. The check on the way in
    /// can be bypassed by a settings file edited by hand, restored from another
    /// machine, or written by an older build — and the cost of one Latin word
    /// slipping into an Urdu prompt is every Urdu recording coming back
    /// romanized. This is the check that actually protects the output, so it
    /// runs where the damage would be done.
    public func promptTerms(for language: TranscriptLanguage) -> [String] {
        var seen = Set<String>()
        var safe: [String] = []
        for term in terms where term.language == language {
            let script = TextScript.classify(term.text)
            guard script == language.script || script == .unknown else { continue }
            guard !term.text.isEmpty, seen.insert(term.text.lowercased()).inserted else { continue }
            safe.append(term.text)
            if safe.count == Self.maximumTermsPerPrompt { break }
        }
        return safe
    }

    /// The vocabulary as a fragment to append to a decode's anchor, or `nil`.
    ///
    /// Written as a plain list rather than a sentence like "the following words
    /// may appear", because the instruction would be in English and putting
    /// English words in front of an Urdu decode is the exact failure this whole
    /// type exists to prevent. Bare terms in the target script carry the hint
    /// without carrying an orthography with them.
    public func promptFragment(for language: TranscriptLanguage) -> String? {
        let safe = promptTerms(for: language)
        guard !safe.isEmpty else { return nil }
        let separator = language.script == .arabic ? "، " : ", "
        return safe.joined(separator: separator)
    }
}

extension TranscriptLanguage {
    /// Languages the user can keep a word list for.
    ///
    /// `.hindustani` is deliberately absent: it is a router-internal state
    /// meaning "Urdu or Hindi, not yet resolved", not something a person
    /// maintains a list of words for. Its decodes draw on the Urdu list, since
    /// they share a script.
    public static var vocabularyLanguages: [TranscriptLanguage] { [.english, .urdu, .hindi] }
}
