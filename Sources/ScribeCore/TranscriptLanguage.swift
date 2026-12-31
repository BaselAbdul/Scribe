import Foundation

/// The languages Scribe routes between.
///
/// Deliberately a closed enum rather than an open `Locale`. The whole design
/// rests on a binary acoustic decision (English vs Hindustani) followed by a
/// register decision (Urdu vs Hindi), and an open set would invite code that
/// pretends to handle languages nothing in the pipeline can actually detect.
/// `Locale` is still available via `locale` for API boundaries that want one.
public enum TranscriptLanguage: String, Sendable, Codable, CaseIterable, Hashable {
    case english
    case urdu
    case hindi
    /// Hindustani heard but not yet resolved to a register. Never persisted as
    /// a final answer — the router always resolves to `.urdu` or `.hindi`
    /// before a segment is finalised, defaulting to Urdu per the user's
    /// preference, and sets `isLanguageAmbiguous` when it had to guess.
    case hindustani

    /// BCP-47 identifier, matching what the Apple recogniser uses.
    public var localeIdentifier: String {
        switch self {
        case .english: "en_US"
        case .urdu: "ur_PK"
        case .hindi: "hi_IN"
        case .hindustani: "ur_PK"
        }
    }

    public var locale: Locale { Locale(identifier: localeIdentifier) }

    /// ISO-639-1 code in the form whisper.cpp's `language` parameter wants.
    ///
    /// This is the value that decides which script whisper emits, so it is
    /// load-bearing: `"ur"` produces Nastaliq, `"hi"` produces Devanagari, and
    /// `"auto"` latches to whichever it guesses from the first 30 s window and
    /// then writes everything in that script. Never pass `"auto"` for a
    /// routed utterance.
    public var whisperCode: String {
        switch self {
        case .english: "en"
        case .urdu: "ur"
        case .hindi: "hi"
        case .hindustani: "ur"
        }
    }

    public var script: TextScript {
        switch self {
        case .english: .latin
        case .urdu, .hindustani: .arabic
        case .hindi: .devanagari
        }
    }

    /// True for the languages that come out of whisper rather than Apple.
    public var isHindustani: Bool {
        switch self {
        case .english: false
        case .urdu, .hindi, .hindustani: true
        }
    }

    public var displayName: String {
        switch self {
        case .english: "English"
        case .urdu: "Urdu"
        case .hindi: "Hindi"
        case .hindustani: "Hindustani"
        }
    }

    /// Short label for the per-segment badge in the transcript view.
    public var badgeLabel: String {
        switch self {
        case .english: "EN"
        case .urdu: "UR"
        case .hindi: "HI"
        case .hindustani: "UR/HI"
        }
    }

    public init?(localeIdentifier: String) {
        let code = localeIdentifier
            .split(whereSeparator: { $0 == "_" || $0 == "-" })
            .first
            .map(String.init)?
            .lowercased()
        switch code {
        case "en": self = .english
        case "ur": self = .urdu
        case "hi": self = .hindi
        case "mul": self = .hindustani
        default: return nil
        }
    }
}

/// Writing system of a stretch of text.
///
/// Kept separate from the language because the two genuinely come apart here:
/// Apple's Indic model emits Latin for Hindustani speech, so a segment can be
/// tagged Urdu while still holding romanized text until whisper's native-script
/// version replaces it.
public enum TextScript: String, Sendable, Codable, CaseIterable {
    case latin
    case arabic
    case devanagari
    case mixed
    case unknown

    /// Drives `.environment(\.layoutDirection, …)` in the transcript view.
    /// Urdu in Nastaliq is meaningless laid out left-to-right.
    public var isRightToLeft: Bool { self == .arabic }

    public var displayName: String {
        switch self {
        case .latin: "Latin"
        case .arabic: "Nastaliq"
        case .devanagari: "Devanagari"
        case .mixed: "Mixed"
        case .unknown: "Unknown"
        }
    }

    /// Classifies text by the script of its letters, ignoring digits,
    /// punctuation and whitespace.
    ///
    /// Used both by the UI to pick a layout direction and by the verification
    /// harness to assert that Urdu really did come back in Nastaliq rather than
    /// romanized — the single most important claim in this milestone.
    public static func classify(_ text: String) -> TextScript {
        var found = Set<TextScript>()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            // Arabic, Arabic Supplement, Arabic Extended-A, presentation forms.
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF,
                 0xFB50...0xFDFF, 0xFE70...0xFEFF:
                found.insert(.arabic)
            // Devanagari + Devanagari Extended.
            case 0x0900...0x097F, 0xA8E0...0xA8FF:
                found.insert(.devanagari)
            case 0x41...0x5A, 0x61...0x7A, 0x00C0...0x024F:
                found.insert(.latin)
            default:
                continue
            }
        }
        if found.isEmpty { return .unknown }
        if found.count == 1 { return found.first! }
        // Latin punctuation or a stray acronym inside Urdu text should not
        // demote the whole segment to "mixed", which would lose RTL layout.
        if found.contains(.arabic) { return .arabic }
        if found.contains(.devanagari) { return .devanagari }
        return .mixed
    }

    /// Proportion of letters belonging to this script, 0...1. `nil` when the
    /// text contains no letters at all.
    public static func fraction(of script: TextScript, in text: String) -> Double? {
        var matching = 0
        var total = 0
        for scalar in text.unicodeScalars {
            let s: TextScript?
            switch scalar.value {
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF,
                 0xFB50...0xFDFF, 0xFE70...0xFEFF: s = .arabic
            case 0x0900...0x097F, 0xA8E0...0xA8FF: s = .devanagari
            case 0x41...0x5A, 0x61...0x7A, 0x00C0...0x024F: s = .latin
            default: s = nil
            }
            guard let s else { continue }
            total += 1
            if s == script { matching += 1 }
        }
        guard total > 0 else { return nil }
        return Double(matching) / Double(total)
    }
}
