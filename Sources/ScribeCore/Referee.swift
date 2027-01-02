/// In which language to ask for a second opinion about a piece of speech.
///
/// Whisper answers in whatever language it is asked for. English that was asked for in Urdu comes
/// back as fluent Urdu with no meaning. So it goes by what was read first, and where nothing was
/// read, by how the piece sounds.
public enum Referee {
    public static func languages(reading: TranscriptLanguage?, sound: LanguageRouter.Family?) -> [TranscriptLanguage] {
        if let reading { return [reading == .english ? .english : .urdu] }
        return switch sound {
        case .english: [.english]
        case .hindustani: [.urdu]
        default: [.english, .urdu]
        }
    }
}
