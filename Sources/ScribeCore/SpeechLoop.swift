import Foundation

/// Spots a recogniser that has got stuck.
///
/// whisper's best known failure is to repeat its last phrase until the window
/// runs out. The words are real and the confidence is high, so nothing else in
/// the pipeline would question it.
public enum SpeechLoop {

    /// True when some phrase of one to eight words is said over and over with
    /// nothing in between, for longer than people do it.
    public static func isStuck(_ text: String) -> Bool {
        let words = text.lowercased()
            .split { !($0.isLetter || $0.isNumber || $0.unicodeScalars.contains { $0.properties.isAlphabetic }) }
        for length in 1...8 where words.count >= length * 3 {
            // A single word needs saying many more times before it is a fault:
            // "no no no no" is a person.
            let needed = length == 1 ? 8 : length == 2 ? 4 : 3
            var run = 0
            for index in length..<words.count {
                run = words[index] == words[index - length] ? run + 1 : 0
                if run >= length * (needed - 1) { return true }
            }
        }
        return false
    }
}
