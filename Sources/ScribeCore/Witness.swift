import Foundation

/// What one recogniser heard in one stretch of audio.
public struct Witness: Sendable, Codable, Equatable {
    public var engine: String
    public var language: TranscriptLanguage
    public var text: String
    /// The recogniser's own opinion, 0...1. `nil` when it does not give one.
    public var confidence: Double?

    public init(engine: String, language: TranscriptLanguage, text: String, confidence: Double?) {
        self.engine = engine
        self.language = language
        self.text = text
        self.confidence = confidence
    }
}

/// How far a line can be trusted.
public enum Certainty: String, Sendable, Codable, CaseIterable {
    /// Independent recognisers heard the same thing, clearly.
    case sure
    /// One strong reading, or agreement on a weak one.
    case likely
    /// Nothing backs this up. Shown as such rather than presented as fact.
    case unclear
}

/// Somebody in a meeting.
public struct SessionPerson: Sendable, Codable, Identifiable, Equatable {
    public var id: String
    /// Set once somebody has said who this is.
    public var name: String?
    public var isUser: Bool

    public init(id: String, name: String? = nil, isUser: Bool = false) {
        self.id = id
        self.name = name
        self.isUser = isUser
    }
}

/// The reading that was picked, and what it was picked over.
public struct ChosenReading: Sendable, Equatable {
    public var witness: Witness
    public var certainty: Certainty
    public var alternatives: [Witness]
    /// Somebody else heard the same.
    public var isBacked = false
}

/// Picks between readings of the same audio.
///
/// It never merges them word by word and never writes text of its own. Whatever
/// ends up in a transcript is something a recogniser actually heard.
public enum WitnessChooser {

    static let sureConfidence = 0.6
    /// `SoundSkeleton.corroboration` is enough to know that two recognisers heard
    /// the same speech. Being sure of the *words* takes more than that: a line
    /// whose second half was mistranslated still scored 0.72 on the strength of its
    /// first. Lines known to be right score 0.75 or more nine times in ten, and
    /// usually 1.
    static let sureSimilarity = 0.75
    static let loneConfidence = 0.8

    /// - Parameter preference: engine names, most trusted first. An engine that
    ///   is not listed ranks after all that are.
    public static func choose(_ witnesses: [Witness], preference: [String]) -> ChosenReading? {
        let heard = witnesses.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        // Only a different engine counts. One model decoding the same audio twice
        // makes the same mistake twice.
        let backed = heard.map { witness in
            heard.contains {
                $0.engine != witness.engine && SoundSkeleton.corroborates($0.text, witness.text)
            }
        }
        func rank(_ index: Int) -> (Int, Int, Double, Int) {
            (backed[index] ? 0 : 1,
             preference.firstIndex(of: heard[index].engine) ?? preference.count,
             -(heard[index].confidence ?? 0),
             index)
        }
        let order = heard.indices.sorted { rank($0) < rank($1) }
        guard let best = order.first else { return nil }

        // One that gives no opinion of itself is as good as its backing.
        let confidence = heard[best].confidence ?? (backed[best] ? 1 : 0)
        let sound = SoundSkeleton.make(heard[best].text)
        let closely = heard.contains {
            $0.engine != heard[best].engine
                && SoundSkeleton.similarity(sound, SoundSkeleton.make($0.text)) >= sureSimilarity
        }
        let certainty: Certainty = switch backed[best] {
        case true: confidence >= sureConfidence && closely ? .sure : .likely
        case false: confidence >= loneConfidence ? .likely : .unclear
        }
        return ChosenReading(witness: heard[best], certainty: certainty,
                             alternatives: order.dropFirst().map { heard[$0] }, isBacked: backed[best])
    }
}
