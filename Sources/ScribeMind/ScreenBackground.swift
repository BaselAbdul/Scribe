import Foundation
import ScribeInsight

/// What was on the screen, kept in its place.
///
/// In real meetings more than half of all words were on the screen: menus, tables, other
/// people's messages. Given all of it, the model reported the menu.
extension MeetingText {
    /// The most of one screen, in words.
    private static let most = 40
    /// How far from a screen something said still counts as being about it.
    private static let near: TimeInterval = 60

    /// The same meeting with each screen cut down to what can help to understand it:
    /// numbers, names, and above all words that were also said.
    func condensingScreen() -> MeetingText {
        struct Piece { var line, order: Int; var text, key: String; var words: Int; var worth: Double }
        let screens = lines.indices.filter { lines[$0].origin == .screen }
        guard !screens.isEmpty else { return self }
        let spoken = lines.filter { $0.origin == .speech }.map { (start: $0.start, end: $0.end, words: EvidenceMatcher.plainWords($0.text)) }
        let everSaid = Set(spoken.flatMap(\.words).filter(Self.isTelling))

        var pieces: [Piece] = [], seenOn: [String: Int] = [:]
        for index in screens {
            let line = lines[index]
            let saidThen = Set(spoken.filter { $0.end >= line.start - Self.near && $0.start <= line.end + Self.near }.flatMap(\.words).filter(Self.isTelling))
            var keys: Set<String> = []
            for (order, part) in line.text.components(separatedBy: " · ").enumerated() {
                let words = EvidenceMatcher.words(part).prefix(Self.most)
                guard let last = words.last else { continue }
                let worth = words.enumerated().reduce(0.0) { sum, word in
                    let plain = word.element.plain
                    return sum + (plain.contains(where: \.isNumber) ? 1 : 0) + (word.offset > 0 && part[word.element.range].first?.isUppercase == true ? 0.5 : 0)
                        + (saidThen.contains(plain) ? 4 : everSaid.contains(plain) ? 1 : 0)
                }
                let key = words.map(\.plain).joined(separator: " ")
                pieces.append(Piece(line: index, order: order, text: words.count < Self.most ? part : String(part[..<last.range.upperBound]), key: key, words: words.count, worth: worth))
                keys.insert(key)
            }
            for key in keys { seenOn[key, default: 0] += 1 }
        }
        // What is there on most screens is the window and not what is in it.
        if screens.count >= 3 { pieces.removeAll { Double(seenOn[$0.key] ?? 0) > Double(screens.count) / 2 } }

        // As much as 300 words beside 500 spoken ones.
        var left = max(Self.most, spoken.reduce(0) { $0 + $1.words.count } * 6 / 10)
        var room: [Int: Int] = [:], taken: Set<String> = [], kept: [Int: [Piece]] = [:]
        for piece in pieces.sorted(by: { ($0.worth / Double($0.words), $1.line, $1.order) > ($1.worth / Double($1.words), $0.line, $0.order) }) {
            guard piece.words <= left, piece.words <= room[piece.line] ?? Self.most, taken.insert(piece.key).inserted else { continue }
            left -= piece.words
            room[piece.line] = (room[piece.line] ?? Self.most) - piece.words
            kept[piece.line, default: []].append(piece)
        }
        var after = self
        after.lines = lines.indices.compactMap { index in
            var line = lines[index]
            guard line.origin == .screen else { return line }
            guard let pieces = kept[index] else { return nil }
            line.text = pieces.sorted { $0.order < $1.order }.map(\.text).joined(separator: " · ")
            return line
        }
        return after
    }

    /// Whether somebody was talking about what a screen shows.
    ///
    /// At least half of what it says was also said, and one of those words is a number, a day
    /// or a name. A word or two in common is a coincidence, and in a table every row has them.
    func isSpokenAbout(_ shown: Evidence) -> Bool {
        var telling: Set<String> = [], firm: Set<String> = []
        for word in EvidenceMatcher.words(shown.quote) where Self.isTelling(word.plain) {
            telling.insert(word.plain)
            if EvidenceMatcher.matters(word.plain) || shown.quote[word.range].first?.isUppercase == true { firm.insert(word.plain) }
        }
        let end = shown.lineIDs.compactMap { shownUntil[$0] }.max() ?? shown.end
        let said = Set(lines.filter { $0.origin == .speech && $0.end >= shown.start - Self.near && $0.start <= end + Self.near }.flatMap { EvidenceMatcher.plainWords($0.text) })
        let common = said.intersection(telling).count
        return common >= 2 && 2 * common >= telling.count && !said.isDisjoint(with: firm)
    }

    private static func isTelling(_ word: String) -> Bool {
        word.contains(where: \.isNumber) || EvidenceMatcher.matters(word) || word.count > 3 && !filler.contains(word)
    }

    private static let filler: Set<String> = ["this", "that", "with", "have", "from", "will", "they", "them", "then", "than", "what", "when", "your", "were",
                                              "been", "here", "there", "about", "some", "just", "like", "also", "into", "over", "only", "other", "these", "those"]
}
