import Foundation

/// Reduces text to the consonants it sounds like, so the same words match
/// whether they were written in Urdu, Hindi or Roman letters.
///
/// It exists so that one recogniser can check another. whisper writes a sentence
/// in Nastaliq, IndicConformer writes it in Devanagari and Apple writes it in
/// Latin letters, and compared as text the three have nothing in common. Compared
/// as consonants they are identical.
///
/// **What agreement means, and what it does not.** On 3,224 lines of this user's
/// library where two recognisers heard the same audio, unrelated lines reached
/// `corroboration` about once in a thousand. So a match is strong evidence. The
/// absence of one is not evidence of an error: a recogniser listening to a
/// language it does not know disagrees with a correct one most of the time.
///
/// Vowels are dropped because Urdu does not write the short ones. That makes a
/// few tiny words indistinguishable (یہ and وہ both reduce to nothing), which is
/// why short text is held to a higher standard.
public enum SoundSkeleton {

    /// Similarity at which two readings count as the same speech.
    public static let corroboration = 0.45
    /// Below this many consonants, `shortCorroboration` applies instead.
    public static let minimumLength = 8
    public static let shortCorroboration = 0.80

    // MARK: Keys

    /// The consonants of one word.
    ///
    /// Repeats are kept unless Roman spelling doubled a letter, because Urdu
    /// writes both d's of مدد and leaves the vowel between them out.
    public static func wordKey(_ word: String) -> String {
        var key = ""
        var previous: Unicode.Scalar?
        // NFC leaves ज़ and ड़ as a letter followed by a nukta, whichever way they
        // were typed, so the nukta is the only form that has to be handled.
        for scalar in word.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars {
            defer { previous = scalar }
            if let digit = scalar.properties.numericType == .decimal
                ? scalar.properties.numericValue : nil {
                key += String(Int(digit))
            } else if scalar == nukta {
                switch key.last {
                case "j": key.removeLast(); key += "z"
                case "d": key.removeLast(); key += "r"
                default: break
                }
            } else if scalar == aspirate || scalar == "h" && previous.map(aspirated.contains) == true {
                // پھ and ph are the sound Hindi writes फ, which is also its f.
                if previous == "پ" || previous == "p" { key.removeLast(); key += "f" }
            } else if previous == "\u{94D}", let sound = consonants[scalar], key.hasSuffix(sound) {
                continue                                        // the च of अच्छा, the म of उम्मीद
            } else if let sound = consonants[scalar], !(scalar.isASCII && scalar == previous) {
                key += sound
            }
        }
        // Written, not heard: یہ, جگہ, जगह.
        if key.hasSuffix("h"), key.count > 1 || previous.map(finalH.contains) == true {
            key.removeLast()
        }
        return key
    }

    /// The consonants of a phrase, with neighbouring repeats collapsed.
    ///
    /// Collapsing matters across word boundaries: recognisers disagree about
    /// where one word stops and the next begins far more than about the sounds.
    /// Digits are never collapsed, because 100 is not 10.
    public static func make(_ text: String) -> String {
        var skeleton = ""
        for word in text.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }) {
            for character in wordKey(String(word))
            where character != skeleton.last || character.isNumber {
                skeleton.append(character)
            }
        }
        return skeleton
    }

    // MARK: Comparing

    /// 1 for identical skeletons, 0 for nothing in common or nothing to compare.
    public static func similarity(_ a: String, _ b: String) -> Double {
        let left = Array(a), right = Array(b)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        var row = Array(0...right.count)
        for i in 1...left.count {
            var next = [i] + Array(repeating: 0, count: right.count)
            for j in 1...right.count {
                next[j] = min(row[j] + 1, next[j - 1] + 1,
                              row[j - 1] + (left[i - 1] == right[j - 1] ? 0 : 1))
            }
            row = next
        }
        return 1 - Double(row[right.count]) / Double(max(left.count, right.count))
    }

    /// How much of `part` can be found, in order, in one place inside `whole`.
    /// 1 when all of it can.
    public static func containment(of part: String, in whole: String) -> Double {
        let part = Array(part), whole = Array(whole)
        guard !part.isEmpty, !whole.isEmpty else { return 0 }
        // Edit distance in which starting late and stopping early are free.
        var row = [Int](repeating: 0, count: whole.count + 1)
        for i in 1...part.count {
            var next = [i] + Array(repeating: 0, count: whole.count)
            for j in 1...whole.count {
                next[j] = min(row[j] + 1, next[j - 1] + 1, row[j - 1] + (part[i - 1] == whole[j - 1] ? 0 : 1))
            }
            row = next
        }
        return 1 - Double(row.min() ?? part.count) / Double(part.count)
    }

    /// Whether two readings, in any scripts, are of the same speech.
    public static func corroborates(_ a: String, _ b: String) -> Bool {
        let left = make(a), right = make(b)
        let needed = min(left.count, right.count) >= minimumLength
            ? corroboration : shortCorroboration
        return similarity(left, right) >= needed
    }

    // MARK: Letters

    private static let nukta: Unicode.Scalar = "\u{093C}"
    private static let aspirate: Unicode.Scalar = "\u{06BE}"
    /// Roman letters after which h is breath rather than a consonant.
    private static let aspirated = Set("bdgjkptsc".unicodeScalars)
    private static let finalH = Set("hہهह".unicodeScalars)

    private static let consonants: [Unicode.Scalar: String] = {
        var table: [Unicode.Scalar: String] = [:]
        for (sound, letters) in [
            ("b", "bبबभ"), ("p", "pپप"), ("f", "fفफ"),
            ("t", "tتٹطतथटठ"), ("s", "sثسصشशषस"),
            ("j", "jجजझ"), ("c", "cچचछ"),
            ("k", "kqxخقکكकख"), ("g", "gغگगघ"),
            ("d", "dدڈदधडढ"), ("z", "zذزضظژ"),
            ("r", "rرڑर"), ("l", "lلलळ"), ("m", "mمम"),
            ("n", "nنںनणञङ\u{0902}\u{0901}"), ("h", "hہهةحह"),
        ] {
            for letter in letters.unicodeScalars { table[letter] = sound }
        }
        return table
    }()
}
