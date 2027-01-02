import CoreMedia
import Foundation

/// A stretch of transcribed speech, tagged with the language it was spoken in.
///
/// Timestamps are **media** time — offsets into the concatenated `.m4a` — so
/// they stay correct across pauses. Use `RecordingTimeline.wallDate(forMedia:)`
/// to recover the wall-clock moment.
///
/// Two deliberate departures from the milestone sketch, both to keep this type
/// losslessly `Codable` into `session.json`:
///
/// * The sketch used `range: CMTimeRange`. `CMTimeRange` has no `Codable`
///   conformance, and hand-rolling one persists a value/timescale pair that is
///   harder to read and diff than two seconds-valued doubles. The seconds stay
///   the stored form and `range` is offered as a computed `CMTimeRange` for the
///   AVFoundation-facing code that wants one.
/// * The sketch used `text: AttributedString`. `AttributedString` only encodes
///   attributes belonging to a declared `AttributeScope`, so round-tripping it
///   would either drop the confidence runs anyway or require a bespoke scope
///   whose only consumer is this file. The plain string is stored and the
///   per-run confidence that mattered is reduced to `confidence` at capture
///   time, which is the only form the router and the UI ever read.
public struct TranscriptSegment: Sendable, Codable, Identifiable, Equatable {
    public let id: UUID
    /// Text as it should be displayed: native script once whisper has run,
    /// Apple's romanized text until then.
    public var text: String
    /// Media-time offset of the start of this segment, in seconds.
    public var startMediaTime: TimeInterval
    public var endMediaTime: TimeInterval
    /// BCP-47 identifier the pipeline attributed this stretch to.
    public var localeIdentifier: String?
    /// Mean of the per-token `transcriptionConfidence` values, 0...1. This is
    /// how well the *recogniser* thinks it heard the words.
    public var confidence: Double?
    /// How sure the router is about the *language*, 0...1. Distinct from
    /// `confidence`: a segment can be transcribed cleanly yet be a coin flip
    /// between Urdu and Hindi.
    public var languageConfidence: Double?
    /// Set when the language was a genuine coin flip. The UI marks these
    /// rather than presenting a confident guess, because Urdu and Hindi are
    /// the same spoken language in different registers and no amount of
    /// acoustic modelling resolves that reliably.
    public var isLanguageAmbiguous: Bool
    /// Set when the user pinned the language by hand, which stops the router
    /// from revising it.
    public var isLanguageOverridden: Bool
    /// Which capture path this came from, so mic and system audio stay
    /// separately attributable.
    public var source: AudioSource
    public var isFinal: Bool
    /// Which engine produced `text`, e.g. `apple.en_US` or
    /// `whisper.large-v3-turbo-q5_0`. Shown in the UI and exported, because
    /// "who said this" is a fair question to ask of a transcript.
    public var engineIdentifier: String?
    /// Apple's romanized text, kept when whisper replaced it with native
    /// script. Retaining it means a retroactive correction is inspectable
    /// rather than a silent overwrite.
    public var romanizedText: String?
    /// Which `SessionPerson` said this, when voices were told apart. `nil` for
    /// every transcript made before that existed, and for lines nobody claimed.
    public var speakerID: String?
    /// How far this line can be trusted, once more than one recogniser has heard
    /// it. `nil` means it was never checked, which is not the same as `.unclear`.
    public var certainty: Certainty?
    /// What the other recognisers heard, kept so an unclear line can be settled
    /// by a person instead of being guessed at.
    public var alternatives: [Witness]?
    /// The words in the letters the recogniser wrote, when they are shown in others. Kept so
    /// that the choice of letters can be changed later.
    public var heard: String?

    public init(id: UUID = UUID(),
                text: String,
                startMediaTime: TimeInterval,
                endMediaTime: TimeInterval,
                localeIdentifier: String? = nil,
                confidence: Double? = nil,
                languageConfidence: Double? = nil,
                isLanguageAmbiguous: Bool = false,
                isLanguageOverridden: Bool = false,
                source: AudioSource = .mixed,
                isFinal: Bool = true,
                engineIdentifier: String? = nil,
                romanizedText: String? = nil,
                speakerID: String? = nil,
                certainty: Certainty? = nil,
                alternatives: [Witness]? = nil,
                heard: String? = nil) {
        self.id = id
        self.text = text
        self.startMediaTime = startMediaTime
        self.endMediaTime = endMediaTime
        self.localeIdentifier = localeIdentifier
        self.confidence = confidence
        self.languageConfidence = languageConfidence
        self.isLanguageAmbiguous = isLanguageAmbiguous
        self.isLanguageOverridden = isLanguageOverridden
        self.source = source
        self.isFinal = isFinal
        self.engineIdentifier = engineIdentifier
        self.romanizedText = romanizedText
        self.speakerID = speakerID
        self.certainty = certainty
        self.alternatives = alternatives
        self.heard = heard
    }

    public var duration: TimeInterval { max(0, endMediaTime - startMediaTime) }

    /// The sketch's `range`, computed. Millisecond timescale is enough for
    /// subtitle output and avoids the rounding artefacts of 600.
    public var range: CMTimeRange {
        CMTimeRange(start: CMTime(seconds: startMediaTime, preferredTimescale: 1000),
                    duration: CMTime(seconds: duration, preferredTimescale: 1000))
    }

    public var language: TranscriptLanguage? {
        localeIdentifier.flatMap(TranscriptLanguage.init(localeIdentifier:))
    }

    /// Script of the text as actually written, which is *not* implied by the
    /// language: an Urdu-tagged segment holds Latin text until whisper's
    /// native-script version lands.
    public var script: TextScript { TextScript.classify(text) }

    public var isRightToLeft: Bool { script.isRightToLeft }

    /// True once the text is in the script its language calls for. The
    /// verification harness asserts this, and the UI uses it to show that a
    /// segment is still waiting on whisper.
    public var isInNativeScript: Bool {
        guard let language else { return true }
        guard language.isHindustani else { return true }
        return script == language.script
    }

    // MARK: Codable

    // Hand-written so that sessions recorded before this milestone — which
    // have no language fields at all — still decode instead of failing the
    // whole session load.
    private enum CodingKeys: String, CodingKey {
        case id, text, startMediaTime, endMediaTime, localeIdentifier
        case confidence, languageConfidence, isLanguageAmbiguous
        case isLanguageOverridden, source, isFinal, engineIdentifier
        case romanizedText, speakerID, certainty, alternatives, heard
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        startMediaTime = try c.decode(TimeInterval.self, forKey: .startMediaTime)
        endMediaTime = try c.decode(TimeInterval.self, forKey: .endMediaTime)
        localeIdentifier = try c.decodeIfPresent(String.self, forKey: .localeIdentifier)
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence)
        languageConfidence = try c.decodeIfPresent(Double.self, forKey: .languageConfidence)
        isLanguageAmbiguous = try c.decodeIfPresent(Bool.self, forKey: .isLanguageAmbiguous) ?? false
        isLanguageOverridden = try c.decodeIfPresent(Bool.self, forKey: .isLanguageOverridden) ?? false
        source = try c.decodeIfPresent(AudioSource.self, forKey: .source) ?? .mixed
        isFinal = try c.decodeIfPresent(Bool.self, forKey: .isFinal) ?? true
        engineIdentifier = try c.decodeIfPresent(String.self, forKey: .engineIdentifier)
        romanizedText = try c.decodeIfPresent(String.self, forKey: .romanizedText)
        speakerID = try c.decodeIfPresent(String.self, forKey: .speakerID)
        certainty = try c.decodeIfPresent(Certainty.self, forKey: .certainty)
        alternatives = try c.decodeIfPresent([Witness].self, forKey: .alternatives)
        heard = try c.decodeIfPresent(String.self, forKey: .heard)
    }
}

/// Which capture path audio came from. Kept distinct so mic and system audio
/// remain separately recoverable rather than being irreversibly summed.
public enum AudioSource: String, Sendable, Codable, CaseIterable {
    case microphone
    case systemAudio
    case mixed

    public var displayName: String {
        switch self {
        case .microphone: "Microphone"
        case .systemAudio: "System Audio"
        case .mixed: "Both sides"
        }
    }
}

/// Which script to render ambiguous Hindustani text in.
///
/// Hindi and Urdu are largely the same spoken language written in different
/// scripts, so the choice of script is a genuine ambiguity rather than a
/// correctness question. This is the tiebreak the router applies when the
/// register lexicon finds no evidence either way; the user's preference is
/// Urdu/Nastaliq.
public enum ScriptPreference: String, Sendable, Codable, CaseIterable {
    case urduNastaliq
    case devanagari
    /// Whatever the engine emitted, unmodified.
    case recogniserDefault

    public var displayName: String {
        switch self {
        case .urduNastaliq: "Urdu (Nastaliq)"
        case .devanagari: "Hindi (Devanagari)"
        case .recogniserDefault: "As recognised"
        }
    }

    /// Language to fall back to when the evidence is genuinely balanced.
    public var fallbackLanguage: TranscriptLanguage {
        switch self {
        case .urduNastaliq: .urdu
        case .devanagari: .hindi
        case .recogniserDefault: .urdu
        }
    }
}
