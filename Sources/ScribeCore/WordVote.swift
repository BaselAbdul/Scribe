import Foundation

/// Settles single words between three recognisers that heard the same sentence.
///
/// The best of them for two languages in one breath was trained on Hindi, and takes the
/// Persian and Arabic words of Urdu for something else: مدت for मुद्रा, نشست for "nurses".
/// The others know those and stumble over English. So the first is believed, except where
/// both others heard one and the same other word. Nothing is ever written that nobody heard.
public enum WordVote {

    public static func settle(_ first: String, _ second: String, _ third: String) -> String {
        func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
        return settle(words(first), words(second), words(third)).joined(separator: " ")
    }

    /// How another reading spells each of some words, where it has the same one.
    static func spellings(of words: [String], in other: String) -> [String?] {
        let base = words.map(SoundSkeleton.wordKey), side = Side(other.split(whereSeparator: \.isWhitespace).map(String.init), beside: base)
        return words.indices.map { index in
            guard let one = side.at[index], !one.text.isEmpty, one.key == base[index], !isRoman(one.text) else { return nil }
            return one.text.trimmingCharacters(in: .punctuationCharacters.union(CharacterSet(charactersIn: "۔،؟")))
        }
    }

    /// Whether a second reading has a word, other than an English one, that the first does
    /// not. Only then can a third change anything.
    public static func isDisputed(_ first: String, by second: String) -> Bool {
        let one = first.split(whereSeparator: \.isWhitespace).map(String.init), base = one.map(SoundSkeleton.wordKey)
        let side = Side(second.split(whereSeparator: \.isWhitespace).map(String.init), beside: base)
        return side.between.contains { $0.contains { $0.key.count > 1 } } || one.indices.contains { index in
            guard let other = side.at[index] else { return base[index].count > 1 }
            return !same(other.key, base[index]) && !(isRoman(one[index]) && SoundSkeleton.similarity(loose(base[index]), loose(other.key)) >= 0.7)
        }
    }

    /// - Parameters:
    ///   - first: the reading to start from.
    ///   - second: the one whose spelling is used where the first is outvoted.
    public static func settle(_ first: [String], _ second: [String], _ third: [String]) -> [String] {
        guard !first.isEmpty, !second.isEmpty, !third.isEmpty else { return first }
        let base = first.map(SoundSkeleton.wordKey), two = Side(second, beside: base), three = Side(third, beside: base)
        var out: [String] = []
        for index in 0...first.count {
            out += two.between[index].filter { word in three.between[index].contains { same(word.key, $0.key) } }.map(\.text)
            guard index < first.count else { break }
            if let a = two.at[index], let b = three.at[index], same(a.key, b.key), !same(a.key, base[index]), !same(b.key, base[index]),
               !isRoman(first[index]) || SoundSkeleton.similarity(loose(base[index]), loose(a.key)) < 0.7 { out.append(a.text) } else { out.append(first[index]) }
        }
        return out
    }

    private typealias Word = (text: String, key: String)

    /// Another reading, laid beside the first.
    private struct Side {
        /// What it has where the first has a word.
        var at: [Word?]
        /// What it has before each word of the first, and after the last.
        var between: [[Word]]

        init(_ words: [String], beside base: [String]) {
            let all = words.map { (text: $0, key: SoundSkeleton.wordKey($0)) }
            at = Array(repeating: nil, count: base.count)
            between = Array(repeating: [], count: base.count + 1)
            let gap = -0.7
            var score = [[Double]](repeating: [Double](repeating: 0, count: all.count + 1), count: base.count + 1), step = score.map { $0.map { _ in 0 } }
            for i in stride(from: 1, through: base.count, by: 1) { score[i][0] = gap * Double(i); step[i][0] = 1 }
            for j in stride(from: 1, through: all.count, by: 1) { score[0][j] = gap * Double(j); step[0][j] = 2 }
            for i in stride(from: 1, through: base.count, by: 1) {
                for j in stride(from: 1, through: all.count, by: 1) {
                    let like = base[i - 1] == all[j - 1].key ? 2 : 2 * SoundSkeleton.similarity(base[i - 1], all[j - 1].key) - 0.8
                    // دوں گا and दूँगा: one word in one alphabet is often two in another.
                    let split = j > 1 && base[i - 1].count > 1 && base[i - 1] == all[j - 2].key + all[j - 1].key
                    let joined = i > 1 && all[j - 1].key.count > 1 && base[i - 2] + base[i - 1] == all[j - 1].key
                    let ways = [score[i - 1][j - 1] + like, score[i - 1][j] + gap, score[i][j - 1] + gap,
                                split ? score[i - 1][j - 2] + 2.5 : -.infinity, joined ? score[i - 2][j - 1] + 2.5 : -.infinity]
                    let best = ways.indices.max { ways[$0] < ways[$1] }!
                    score[i][j] = ways[best]
                    step[i][j] = best
                }
            }
            var i = base.count, j = all.count
            while i > 0 || j > 0 {
                switch step[i][j] {
                case 0 where i > 0 && j > 0: at[i - 1] = all[j - 1]; i -= 1; j -= 1
                case 3: at[i - 1] = (all[j - 2].text + " " + all[j - 1].text, base[i - 1]); i -= 1; j -= 2
                case 4: at[i - 2] = (all[j - 1].text, base[i - 2]); at[i - 1] = ("", base[i - 1]); i -= 2; j -= 1
                case 1: i -= 1
                default: between[i].insert(all[j - 1], at: 0); j -= 1
                }
            }
        }
    }

    private static func isRoman(_ word: String) -> Bool { word.unicodeScalars.allSatisfy { $0.value < 0x250 } }

    /// English spelling is not sound: the c of "client" is a k, and the s of "design" a z.
    private static func loose(_ key: String) -> String {
        key.reduce(into: "") { out, letter in
            let sound = ["c": "k", "q": "k", "z": "s", "j": "g"][letter] ?? letter
            if out.last != sound { out.append(sound) }
        }
    }

    /// Strict, because two that are only alike are two different mistakes.
    private static func same(_ a: String, _ b: String) -> Bool { a == b && !a.isEmpty || min(a.count, b.count) >= 4 && SoundSkeleton.similarity(a, b) >= 0.8 }
}
