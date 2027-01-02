import Foundation

/// Makes sentences of a string of words.
///
/// The best recogniser for two languages writes English without capitals and nothing at all
/// between sentences. Whisper does write them, so they are taken from it wherever it heard
/// the same word, and put in by rule where it did not. Not one word is ever changed.
public enum Sentences {

    /// - Parameters:
    ///   - other: what another listener wrote of the same moment.
    ///   - names: how the user writes the names and terms that come up.
    public static func tidy(_ text: String, like other: String = "", names: [String] = []) -> String {
        var words = text.split(whereSeparator: \.isWhitespace).map { Piece(String($0)) }.filter { !$0.word.isEmpty }
        guard !words.isEmpty else { return "" }
        let isUrdu = words.contains { $0.script == .urdu }, isHindi = !isUrdu && words.contains { $0.script == .hindi }

        let marks = other.split(whereSeparator: \.isWhitespace).map { Piece(String($0)) }.filter { !$0.word.isEmpty }
        for (index, twin) in pairs(words, marks) {
            if words[index].script == .roman, words[index].word.lowercased() == marks[twin].word.lowercased() { words[index].word = marks[twin].word }
            if words[index].after.isEmpty { words[index].after = marks[twin].after }
        }
        let known = Dictionary(names.flatMap { $0.split(separator: " ").map(String.init) }.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var begins = true
        for index in words.indices {
            if words[index].script == .roman {
                let plain = words[index].word.lowercased()
                if let name = known[plain] { words[index].word = name } else if plain == "i" || plain.hasPrefix("i'") || plain.hasPrefix("i’") { words[index].word = "I" + words[index].word.dropFirst() } else if begins {
                    words[index].word = words[index].word.prefix(1).uppercased() + words[index].word.dropFirst()
                }
            }
            begins = words[index].endsSentence
        }
        if !words[words.count - 1].endsSentence { words[words.count - 1].after = isQuestion(words) ? "?" : "." }
        let style: [Character: Character] = isUrdu ? ["?": "؟", ",": "،", ".": "۔", "।": "۔", ";": "؛"] : isHindi ? ["؟": "?", "،": ",", ".": "।", "۔": "।"] : ["؟": "?", "،": ",", "।": ".", "۔": "."]
        return words.map { $0.word + String($0.after.map { style[$0] ?? $0 }) }.joined(separator: " ")
    }

    private enum Script { case roman, urdu, hindi }
    private static let marks: Set<Character> = [".", ",", "?", "!", "।", "۔", "،", "؟", ";", "؛", ":"]

    private struct Piece {
        var word: String, after: String, script: Script

        init(_ text: String) {
            var word = Substring(text), after = ""
            while let last = word.last, Sentences.marks.contains(last) || "\"”»)—–".contains(last) { if Sentences.marks.contains(last) { after = String(last) }; word.removeLast() }
            while let first = word.first, "\"“«(—–-".contains(first) { word.removeFirst() }
            self.word = String(word)
            self.after = after
            script = word.unicodeScalars.contains { (0x600...0x6FF).contains($0.value) } ? .urdu : word.unicodeScalars.contains { (0x900...0x97F).contains($0.value) } ? .hindi : .roman
        }

        var key: String { script == .roman ? word.lowercased() : SoundSkeleton.wordKey(word) }
        var endsSentence: Bool { after.contains { ".?!।۔؟".contains($0) } }
    }

    /// The words that both have, in order.
    private static func pairs(_ a: [Piece], _ b: [Piece]) -> [(Int, Int)] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        let one = a.map(\.key), two = b.map(\.key)
        var same = [[Int]](repeating: [Int](repeating: 0, count: two.count + 1), count: one.count + 1)
        for i in one.indices.reversed() { for j in two.indices.reversed() { same[i][j] = one[i] == two[j] && !one[i].isEmpty ? same[i + 1][j + 1] + 1 : max(same[i + 1][j], same[i][j + 1]) } }
        var out: [(Int, Int)] = [], i = 0, j = 0
        while i < one.count, j < two.count {
            if one[i] == two[j], !one[i].isEmpty { out.append((i, j)); i += 1; j += 1 } else if same[i + 1][j] >= same[i][j + 1] { i += 1 } else { j += 1 }
        }
        return out
    }

    /// From its first word, or its first two: "can we", but not "can openers".
    private static func isQuestion(_ words: [Piece]) -> Bool {
        let start = (words.lastIndex { $0.endsSentence }).map { $0 + 1 } ?? 0
        guard start < words.count else { return false }
        let first = words[start].word.lowercased(), second = start + 1 < words.count ? words[start + 1].word.lowercased() : ""
        // "Do it on Monday" asks for nothing but a pen.
        if first == "do" || first == "have" { return ["i", "you", "we", "they"].contains(second) }
        return asking.contains(first) || helping.contains(first) && subjects.contains(second)
    }
    private static let asking: Set<String> = ["who", "whom", "whose", "what", "when", "where", "why", "how", "which", "what's", "who's", "where's", "how's", "کیا", "کون", "کب", "کہاں", "کیوں", "کیسے", "کتنا", "کتنے", "کتنی",
                                              "क्या", "कौन", "कब", "कहाँ", "कहां", "क्यों", "कैसे", "कितना", "कितने", "कितनी"]
    private static let helping: Set<String> = ["is", "are", "am", "was", "were", "do", "does", "did", "can", "could", "will", "would", "shall", "should", "have", "has", "had", "may", "might", "isn't", "aren't", "don't", "doesn't", "didn't", "can't", "won't"]
    private static let subjects: Set<String> = ["i", "you", "we", "they", "he", "she", "it", "this", "that", "these", "those", "there", "the", "a", "an", "any", "anybody", "anyone", "everybody", "everyone", "somebody", "someone", "my", "your", "our", "their", "his", "her"]
}
