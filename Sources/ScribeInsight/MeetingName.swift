import Foundation

/// A name for a meeting that nobody named.
///
/// The model suggests it, from the outline and the brief and not from the recording. It is used only
/// when it names a subject, and when everything in it is in what it was made from.
public enum MeetingName {
    /// Words that could stand over any meeting.
    private static let empty: Set<String> = ["meeting", "meetings", "discussion", "discussions", "discussing", "call", "team", "update", "updates", "sync", "conversation", "recording", "review",
                                             "general", "various", "topics", "work", "project", "planning", "session", "chat", "status", "about", "and", "the", "a", "an", "of", "for", "on", "in", "to", "with", "new", "next", "from", "by", "its", "how", "what", "when"]

    public static func accepted(_ raw: String, from source: String) -> String? {
        let edges = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "\"'“”‘’.,:;-"))
        let name = raw.trimmingCharacters(in: edges)
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (2...8).contains(words.count), name.count <= 60, !EnglishText.hasOtherLetters(name) else { return nil }

        let known = Set(EvidenceMatcher.plainWords(source))
        var unknown = 0, subjects = 0
        for (index, word) in words.enumerated() {
            guard let plain = EvidenceMatcher.plainWords(word).first else { continue }
            if empty.contains(plain) { continue }
            subjects += 1
            if known.contains(where: { isSame($0, plain) }) { continue }
            // A name or a number that was not in it was made up.
            if plain.contains(where: \.isNumber) || (index > 0 && word.first?.isUppercase == true) { return nil }
            unknown += 1
        }
        guard subjects > 0, unknown <= 1, unknown < subjects else { return nil }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// "Moving" and "moves" are the same word here.
    private static func isSame(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let shared = a.commonPrefix(with: b).count
        return shared >= 5 || (shared >= 3 && shared >= max(a.count, b.count) - 3 && !a.contains(where: \.isNumber) && !b.contains(where: \.isNumber))
    }
}
