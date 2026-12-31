import Foundation

/// Decides Urdu vs Hindi by vocabulary register.
///
/// This is the honest part of the design. English vs Hindustani is an
/// *acoustic* distinction and can be detected reliably. Urdu vs Hindi is not:
/// they are the same spoken language, and the difference lives in which
/// vocabulary a speaker reaches for — Persian and Arabic loanwords for the
/// Urdu register, Sanskrit-derived words for the Hindi one. Nothing in the
/// audio settles it. So the only available evidence is lexical, and it is
/// often absent: a sentence built entirely from the shared core vocabulary is
/// genuinely both languages at once.
///
/// The lexicon therefore scores *romanized* tokens, because at the moment the
/// routing decision is made the only text available is Apple's transcript,
/// which emits Latin for all Hindustani speech. Native-script forms are also
/// carried so a segment can be rescored after whisper has produced Nastaliq or
/// Devanagari.
public struct RegisterLexicon: Sendable {

    /// Outcome of scoring one stretch of text.
    public struct Score: Sendable, Equatable {
        /// Count of tokens that only the Urdu register would use.
        public let urduMarkers: Int
        /// Count of tokens that only the Hindi register would use.
        public let hindiMarkers: Int
        /// Count of tokens known to be register-neutral. Distinguishes "the
        /// speaker used only shared vocabulary" from "these were words we have
        /// never seen", which are very different kinds of ignorance.
        public let sharedMarkers: Int
        public let tokenCount: Int

        /// -1 is unambiguously Hindi register, +1 unambiguously Urdu, 0 is
        /// balanced or silent.
        public var bias: Double {
            let total = urduMarkers + hindiMarkers
            guard total > 0 else { return 0 }
            return Double(urduMarkers - hindiMarkers) / Double(total)
        }

        /// True when no register marker fired at all, whether because the
        /// speaker used only shared vocabulary or because nothing matched.
        public var isSilent: Bool { urduMarkers == 0 && hindiMarkers == 0 }

        /// How much weight the router should give `bias`. One marker in a long
        /// sentence is weak evidence; three markers agreeing is strong.
        public var strength: Double {
            let decisive = Double(max(urduMarkers, hindiMarkers))
            let contested = Double(min(urduMarkers, hindiMarkers))
            guard decisive > 0 else { return 0 }
            // Saturates at two unopposed markers, which is deliberately
            // generous: register markers are rare enough in ordinary speech
            // that requiring three meant a sentence containing exactly one
            // unmistakable Sanskritic word was still reported as a coin flip.
            // Measured case: "हमारा उदेशय पूर्ण रूप से स्पश्थ होना आवश्यक है"
            // scored one marker for Hindi and none against, and was rejected
            // by a hair. One unopposed marker is moderate evidence, not none.
            let margin = max(0, decisive - contested)
            return min(1, margin / 2)
        }

        /// The register this text points at, or `nil` for no usable evidence.
        public var indicatedLanguage: TranscriptLanguage? {
            guard !isSilent, urduMarkers != hindiMarkers else { return nil }
            return urduMarkers > hindiMarkers ? .urdu : .hindi
        }
    }

    private let urduTokens: Set<String>
    private let hindiTokens: Set<String>
    private let sharedTokens: Set<String>

    public var urduTokenCount: Int { urduTokens.count }
    public var hindiTokenCount: Int { hindiTokens.count }
    public var sharedTokenCount: Int { sharedTokens.count }

    public init(urdu: Set<String>, hindi: Set<String>, shared: Set<String>) {
        // A token claimed by both registers is evidence for neither, and
        // silently letting one bucket win would make the classifier's
        // behaviour depend on set iteration order.
        let contested = urdu.intersection(hindi)
        self.urduTokens = urdu.subtracting(contested)
        self.hindiTokens = hindi.subtracting(contested)
        self.sharedTokens = shared.union(contested)
    }

    public func score(_ text: String) -> Score {
        var urdu = 0, hindi = 0, shared = 0, total = 0
        for token in Self.tokenize(text) {
            total += 1
            if urduTokens.contains(token) { urdu += 1 }
            else if hindiTokens.contains(token) { hindi += 1 }
            else if sharedTokens.contains(token) { shared += 1 }
        }
        return Score(urduMarkers: urdu, hindiMarkers: hindi,
                     sharedMarkers: shared, tokenCount: total)
    }

    /// Splits on anything that is not a letter or a combining mark, lowercases,
    /// and strips Latin diacritics.
    ///
    /// Romanized Hindustani has no orthography worth the name — the same word
    /// appears as `zaroori`, `zarūrī` and `zaruri` — so folding diacritics
    /// away is what makes a fixed word list match real transcripts. Arabic and
    /// Devanagari marks are *not* stripped, because there they are part of the
    /// spelling rather than decoration.
    static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .split(whereSeparator: { !$0.isLetter && !("\u{064B}"..."\u{0652}").contains($0) })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    // MARK: Loading

    private struct Document: Decodable {
        struct Bucket: Decodable {
            var romanized: [String] = []
            var native: [String] = []
        }
        struct SharedBucket: Decodable {
            var romanized: [String] = []
        }
        let version: Int
        let urdu: Bucket
        let hindi: Bucket
        let shared: SharedBucket
    }

    public static func load(from url: URL) throws -> RegisterLexicon {
        let doc = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
        return RegisterLexicon(
            urdu: Set((doc.urdu.romanized + doc.urdu.native).map { normalise($0) }),
            hindi: Set((doc.hindi.romanized + doc.hindi.native).map { normalise($0) }),
            shared: Set(doc.shared.romanized.map { normalise($0) }))
    }

    private static func normalise(_ token: String) -> String {
        tokenize(token).first ?? token.lowercased()
    }

    /// Loads `register-lexicon.json` from wherever it actually is, falling back
    /// to a compiled-in core list.
    ///
    /// Deliberately not `Bundle.module`: SwiftPM's generated accessor calls
    /// `fatalError` when it cannot find its resource bundle, which would turn a
    /// missing data file into a crash on launch. A degraded classifier is a far
    /// better outcome than a dead app, so the search is explicit and the
    /// fallback is unconditional. A user-supplied copy in Application Support
    /// wins, so the word lists can be extended without a rebuild.
    public static func loadDefault(searching extraDirectories: [URL] = []) -> RegisterLexicon {
        var candidates: [URL] = []
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Scribe/register-lexicon.json")
        if let support { candidates.append(support) }
        candidates += extraDirectories.map { $0.appendingPathComponent("register-lexicon.json") }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("register-lexicon.json"))
        }
        let executableDirectory = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
        candidates.append(executableDirectory.appendingPathComponent("register-lexicon.json"))
        // Running out of .build during development, with the repo two levels up.
        candidates.append(executableDirectory
            .appendingPathComponent("../../../Resources/register-lexicon.json")
            .standardizedFileURL)

        for url in candidates {
            if let lexicon = try? load(from: url) { return lexicon }
        }
        return fallback
    }

    /// Enough markers to be useful if the JSON is missing entirely. Not a
    /// substitute for it — the shipped file is an order of magnitude larger.
    public static let fallback = RegisterLexicon(
        urdu: [
            "zaroori", "zaruri", "zarurat", "zaroorat", "mushkil", "waqt", "wakt",
            "mulk", "zaban", "zuban", "kitaab", "kitab", "sawaal", "sawal",
            "mukammal", "tajurba", "tajruba", "ijaazat", "ijazat", "taaluq",
            "khayaal", "khyal", "imtihaan", "hukoomat", "maalum", "malum",
            "insaan", "dost", "shukriya", "muamla", "muamala", "ghaur", "gaur",
            "faisla", "faisala", "tabdeeli", "tafseel", "tafsil", "sharoo",
            "khatam", "intezaar", "intezar", "mehnat", "mauqa", "mauka",
            "tayyar", "taiyar", "mashwara", "iqtidar", "raabta", "rabta",
            "ittefaq", "haqeeqat", "haqiqat", "tareekh", "tarikh", "sahi",
            "ghalat", "galat", "aakhir", "akhir", "shuru", "qeemat", "qimat",
            "ضروری", "مشکل", "وقت", "ملک", "زبان", "کتاب", "سوال", "مکمل",
            "تجربہ", "اجازت", "تعلق", "خیال", "امتحان", "حکومت", "معلوم",
            "انسان", "دوست", "شکریہ", "معاملہ", "غور", "فیصلہ", "تفصیل",
        ],
        hindi: [
            "aavashyak", "avashyak", "kathin", "samay", "desh", "bhasha",
            "pustak", "prashn", "prashna", "sampoorna", "sampurna", "anubhav",
            "anumati", "sambandh", "vichaar", "vichar", "pareeksha", "pariksha",
            "sarkar", "gyaat", "gyat", "manushya", "mitra", "dhanyavaad",
            "dhanyavad", "vishay", "nirnay", "parivartan", "vivaran", "aarambh",
            "arambh", "samapt", "prateeksha", "pratiksha", "parishram",
            "avsar", "taiyaari", "salaah", "adhikaar", "adhikar", "sampark",
            "sanyog", "vaastavikta", "vastavikta", "tithi", "uchit", "anuchit",
            "ant", "shuruaat", "mulya", "rochak", "prayog", "karya", "uddeshya",
            "आवश्यक", "कठिन", "समय", "देश", "भाषा", "पुस्तक", "प्रश्न",
            "सम्पूर्ण", "अनुभव", "अनुमति", "सम्बन्ध", "विचार", "परीक्षा",
            "सरकार", "ज्ञात", "मनुष्य", "मित्र", "धन्यवाद", "विषय", "निर्णय",
            "परिवर्तन", "विवरण", "रोचक", "प्रयोग", "कार्य",
        ],
        shared: [
            "hai", "hain", "tha", "thi", "the", "hoga", "hogi", "ho", "hua",
            "mujhe", "mujhko", "aap", "aapse", "aapko", "tum", "main", "mera",
            "meri", "hum", "hamein", "humein", "wo", "woh", "ye", "yeh", "is",
            "us", "kya", "kyun", "kyu", "kaise", "kahan", "kab", "kaun",
            "nahi", "nahin", "na", "haan", "ha", "bahut", "bohot", "aur",
            "lekin", "magar", "phir", "abhi", "ab", "kal", "aaj", "karna",
            "karni", "karne", "kar", "karta", "karti", "karte", "kiya",
            "hona", "dena", "lena", "jana", "aana", "dekhna", "sunna", "baat",
            "kaam", "log", "ek", "do", "teen", "char", "paanch", "sab",
            "kuch", "koi", "sath", "saath", "liye", "bina", "par", "se", "ko",
            "ka", "ki", "ke", "mein", "me", "acha", "accha", "theek", "thik",
        ])
}
