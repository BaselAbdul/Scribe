import Foundation

/// Who a voice might be, and what that rests on.
public struct NameSuggestion: Sendable, Equatable {
    public var name: String
    /// One sentence the user can check.
    public var reason: String
    public init(name: String, reason: String) { self.name = name; self.reason = reason }
}

/// Finds names for voices in what was said and in the calendar.
///
/// Only ever to ask. A wrong name puts promises in the wrong mouth, so when two would fit,
/// nobody is suggested.
public enum NameFinder {

    public static func suggestions(in lines: [TranscriptSegment], people: [SessionPerson], invited: [String]) -> [String: NameSuggestion] {
        let taken = Set(people.compactMap { $0.name?.lowercased().split(separator: " ").first.map(String.init) })
        let nameless = Set(people.filter { $0.name == nil && !$0.isUser && $0.id != SessionPerson.someoneID }.map(\.id))
        guard !nameless.isEmpty else { return [:] }
        let first = Set(invited.compactMap { $0.split(separator: " ").first.map { $0.lowercased() } })
        /// Somebody from the calendar, or a word with a capital that is in no dictionary.
        func isName(_ word: String) -> Bool { word.count >= 3 && word.first?.isUppercase == true && (first.contains(word.lowercased()) || !ExpectedWords.isCommon(word)) }

        // How often each voice was each name: saying so counts for much more than answering.
        var said: [String: [String: Int]] = [:], answered: [String: [String: Int]] = [:]
        for (index, line) in lines.enumerated() {
            guard let speaker = line.speakerID else { continue }
            let words = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
            if nameless.contains(speaker), let name = introduced(words), isName(name) { said[speaker, default: [:]][name, default: 0] += 1 }
            guard let name = called(words), isName(name), index + 1 < lines.count else { continue }
            let next = lines[index + 1]
            if let who = next.speakerID, who != speaker, nameless.contains(who), next.startMediaTime - line.endMediaTime < 5 { answered[who, default: [:]][name, default: 0] += 1 }
        }

        var found: [String: NameSuggestion] = [:]
        for (votes, reason) in [(said, { (_: String) in "They said who they are." }), (answered, { "They answered when somebody said \u{201C}\($0)\u{201D}." })] {
            for (voice, names) in votes where found[voice] == nil {
                let order = names.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
                guard let best = order.first, order.count == 1 || order[1].value * 3 <= best.value, !taken.contains(best.key.lowercased()),
                      !found.values.contains(where: { $0.name.lowercased() == best.key.lowercased() }),
                      // The same name fits another voice nearly as well.
                      !votes.contains(where: { $0.key != voice && ($0.value[best.key] ?? 0) * 3 > best.value }) else { continue }
                found[voice] = NameSuggestion(name: best.key, reason: reason(best.key))
            }
        }
        let others = people.filter { !$0.isUser && $0.id != SessionPerson.someoneID }
        if others.count == 1, invited.count == 1, nameless.contains(others[0].id), found[others[0].id] == nil {
            found[others[0].id] = NameSuggestion(name: invited[0], reason: "They are the only other person your calendar has for this meeting.")
        }
        return found
    }

    private static func plain(_ word: String) -> String { word.trimmingCharacters(in: CharacterSet.letters.inverted) }

    /// "I am Sana", "this is Sana", "main Sana bol rahi hoon".
    private static func introduced(_ words: [String]) -> String? {
        let low = words.map { plain($0).lowercased() }
        for index in words.indices.dropLast() {
            let next = words[index + 1]
            guard !next.contains("'"), !next.contains("’") else { continue }
            let before = index > 0 ? low[index - 1] : ""
            if low[index] == "am" && before == "i" || low[index] == "is" && ["this", "name"].contains(before) || ["i'm", "i’m"].contains(words[index].lowercased()) { return plain(next) }
            if ["main", "mein", "میں", "मैं"].contains(low[index]) || ["میں", "मैं"].contains(words[index]), index + 2 < words.count, ["bol", "baat", "بول", "بات", "बोल", "बात"].contains(words[index + 2].lowercased()) { return plain(next) }
        }
        return nil
    }

    /// Said to somebody: first with a comma, last, or after thanks or a greeting.
    private static func called(_ words: [String]) -> String? {
        guard words.count >= 2 else { return nil }
        if words[0].hasSuffix(",") || words[0].hasSuffix("،") { return plain(words[0]) }
        let low = words.map { plain($0).lowercased() }
        if ["thanks", "hi", "hello", "hey", "okay", "ok"].contains(low[0]), !words[0].hasSuffix(".") , words.count <= 3 || words[1].hasSuffix(",") { return plain(words[1]) }
        if low[0] == "thank", low[1] == "you", words.count == 3 { return plain(words[2]) }
        if words.count >= 3, words[words.count - 2].hasSuffix(","), words.last?.hasSuffix("?") == true || words.last?.hasSuffix(".") == true { return plain(words[words.count - 1]) }
        return nil
    }
}
