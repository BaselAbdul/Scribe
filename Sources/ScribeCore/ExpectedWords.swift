import Foundation

/// The names and terms that are likely to come up in one meeting.
///
/// A recogniser writes "cube and eighties" for a word it has hardly ever heard. If that
/// word is on a slide at the time, or somebody of that name was invited, there is little
/// doubt what was said.
///
/// Words from one meeting are for that meeting. Only what the user has written themselves,
/// as a correction or in their own list, is used everywhere.
public struct ExpectedWords: Sendable, Equatable {
    public static let most = 100
    public var terms: [String]

    /// In the order in which they are trusted.
    public static func gather(corrections: [String] = [], vocabulary: [String] = [], attendees: [String] = [], screen: [String] = []) -> ExpectedWords {
        var terms: [String] = [], seen: Set<String> = []
        func add(_ term: String) {
            let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (2...40).contains(term.count), terms.count < most, seen.insert(term.lowercased()).inserted else { return }
            terms.append(term)
        }
        corrections.forEach(add)
        vocabulary.forEach(add)
        for name in attendees where !name.contains("@") { name.split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "-" }).map(String.init).filter { $0.count > 2 }.forEach(add) }

        var count: [String: Int] = [:], order: [String] = []
        for text in screen {
            for word in text.split(whereSeparator: \.isWhitespace) where !word.contains("/") && !word.contains("@") && !word.contains("\\") {
                let plain = word.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
                guard (4...20).contains(plain.count), plain.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), plain.first!.isUppercase || plain.dropFirst().contains(where: \.isUppercase),
                      plain.contains(where: \.isLowercase), plain.first!.isLetter, !isCommon(plain) else { continue }
                if count[plain, default: 0] == 0 { order.append(plain) }
                count[plain, default: 0] += 1
            }
        }
        // What is on many screens is what the meeting is about.
        order.enumerated().sorted { (count[$0.element]!, $1.offset) > (count[$1.element]!, $0.offset) }.forEach { add($0.element) }
        return ExpectedWords(terms: terms)
    }

    /// What a correction teaches: the names and terms in it that were not there before.
    public static func learned(from old: String, to new: String) -> [String] {
        func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet.alphanumerics.inverted) } }
        let before = Set(words(old).map { $0.lowercased() })
        return words(new).filter { $0.count >= 3 && $0.allSatisfy(\.isASCII) && $0.contains(where: \.isUppercase) && !before.contains($0.lowercased()) && !isCommon($0) }
    }

    /// Whether any English reader would know how to spell it.
    static func isCommon(_ word: String) -> Bool {
        let plain = word.lowercased()
        if newer.contains(plain) || known.contains(plain) { return true }
        for end in ["s", "es", "ed", "d", "ing", "er", "ly"] where plain.hasSuffix(end) && plain.count - end.count >= 3 {
            let stem = String(plain.dropLast(end.count))
            if known.contains(stem) || newer.contains(stem) || end == "ing" && known.contains(stem + "e") { return true }
        }
        return plain.hasSuffix("ies") && known.contains(plain.dropLast(3) + "y")
    }

    /// The word list that comes with every Mac. Names are in it with a capital, and so are
    /// not found here.
    private static let known: Set<String> = {
        guard let all = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) else { return [] }
        return Set(all.split(separator: "\n").map(String.init).filter { $0.first?.isLowercase == true })
    }()

    /// It is from 1934.
    private static let newer: Set<String> = Set("""
        monday tuesday wednesday thursday friday saturday sunday january february march april june july august september october november december
        email inbox login logout signup website online offline app download upload screenshot laptop smartphone internet software hardware database username password checkbox dropdown popup
        sidebar toolbar workflow startup blog podcast video audio photo emoji browser backend frontend roadmap spreadsheet timeline deadline onboarding feedback dashboard homepage webinar
        english chat admin config setup backup metadata filename okay info demo url desktop server user users deploy deployed sync reset unread zoom scroll tab tabs menu print undo redo paste cut copy
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
