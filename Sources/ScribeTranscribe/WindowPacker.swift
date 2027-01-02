import Foundation
import ScribeCore

/// Fills the half minute that Whisper listens to, however short a piece is.
///
/// Most of what people say in a meeting takes two or three seconds, and listening to it
/// takes as long as listening to thirty. Together they take a fifth of the time. What comes
/// back has no times, though, and the words have to go back to whoever said them. So a word
/// is spoken between the pieces that nobody says in a meeting, and the text is cut where it
/// was written down. If it is not there exactly as often as it should be, nothing is cut.
public enum WindowPacker {

    /// Runs of neighbours, by their place in the list.
    public static func pack(_ lengths: [Double], marker: Double, limit: Double = 27) -> [[Int]] {
        var windows: [[Int]] = [], length = 0.0
        for (index, one) in lengths.enumerated() {
            if windows.isEmpty || length + marker + one > limit { windows.append([index]); length = one } else {
                windows[windows.count - 1].append(index)
                length += marker + one
            }
        }
        return windows
    }

    public static func sound(of pieces: [[Float]], marker: [Float]) -> [Float] { Array(pieces.joined(separator: marker)) }

    /// - Returns: `nil` when it is not certain where one piece ends and the next begins.
    public static func cut(_ heard: Heard, into count: Int) -> [[HeardWord]]? {
        var out: [[HeardWord]] = [[]], index = 0
        let sounds = heard.words.map { SoundSkeleton.wordKey($0.text) }
        while index < sounds.count {
            if isMarker(sounds[index]) { out.append([]); index += 1 } else if index + 1 < sounds.count, ["pn", "fn"].contains(sounds[index]), isMarker(sounds[index] + sounds[index + 1]) {
                out.append([])
                index += 2
            } else {
                out[out.count - 1].append(heard.words[index])
                index += 1
            }
        }
        return out.count == count ? out : nil
    }

    /// "Pineapple", पाइनएप्पल and what else is made of it.
    private static func isMarker(_ sound: String) -> Bool { ["pnpl", "pnppl", "fnpl", "fnppl"].contains(sound) }
}
