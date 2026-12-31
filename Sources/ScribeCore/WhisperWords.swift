import Foundation

/// Whether what Whisper heard may replace the quick preview.
///
/// Whisper writes every line, because it hears far better. It also has three known
/// faults, and each of them would delete real words: it fills silence with "thank you",
/// it gets stuck on a phrase, and now and then it returns only the beginning.
public enum WhisperWords {
    public enum Verdict: Sendable, Equatable { case use, askAgain, keep }

    /// - Parameters:
    ///   - quick: what the preview had, or `nil` when there is none in this language.
    ///   - seconds: how long the speech was.
    public static func judge(_ whisper: String, against quick: String?, seconds: TimeInterval) -> Verdict {
        let heard = words(whisper), before = quick.map(words)
        if invented.contains(heard.joined(separator: " ")), let before, Set(before).isDisjoint(with: heard) { return .keep }
        if heard.isEmpty || SpeechLoop.isStuck(whisper) { return .askAgain }
        // Nobody says more than seven words a second.
        if heard.count > 8, Double(heard.count) > seconds * 7 { return .askAgain }
        if let before, before.count >= 6, heard.count * 2 < before.count { return .askAgain }
        return .use
    }

    /// Whether a stretch in which somebody was heard has far fewer words than people say in
    /// that time. Slow speech is two a second.
    public static func isTooLittle(_ text: String, seconds: TimeInterval) -> Bool { seconds >= 6 && Double(count(text)) < seconds * 0.7 }

    public static func count(_ text: String) -> Int { words(text).count }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" || $0.unicodeScalars.contains { $0.properties.isAlphabetic }) }.map(String.init)
    }

    /// What it writes for a quiet room, learnt from the ends of videos.
    private static let invented: Set<String> = ["thank you", "thanks for watching", "thank you very much", "thank you for watching", "thanks", "you", "bye", "bye bye", "so", "the end",
                                                "please subscribe", "subtitles by the amara org community"]
}
