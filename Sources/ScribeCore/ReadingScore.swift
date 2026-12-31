import Foundation

/// Which of two readings of the same speech, one in each language, is what was said.
///
/// Told the wrong language, Whisper translates. What it writes then is fluent, and two
/// things give it away: it is much less certain of its own words, and they do not sound like
/// what another recogniser heard.
public enum ReadingScore {

    /// - Parameters:
    ///   - language: how likely this language is, by ear, from 0 to 1.
    ///   - other: the sound of what another recogniser wrote, or nothing.
    public static func of(_ text: String, confidence: [Double], language: Double, seconds: TimeInterval, other: String) -> Double {
        let certain = confidence.isEmpty ? 0.5 : confidence.reduce(0, +) / Double(confidence.count), sound = SoundSkeleton.make(text)
        let alike = other.count >= SoundSkeleton.minimumLength && sound.count >= 4 ? SoundSkeleton.similarity(sound, other) : 0
        return certain + 0.2 * language + 0.5 * alike - (WhisperWords.isTooLittle(text, seconds: seconds) ? 0.4 : 0)
    }
}
