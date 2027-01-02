import Foundation

/// One line of a meeting, spoken or shown.
public struct EvidenceLine: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval
    public var origin: Evidence.Origin
    /// Who said it, for a spoken line.
    public var speakerID: String?
    public var isUnclear: Bool

    public init(id: UUID, text: String, start: TimeInterval, end: TimeInterval, origin: Evidence.Origin,
                speakerID: String? = nil, isUnclear: Bool = false) {
        self.id = id
        self.text = text
        self.start = start
        self.end = end
        self.origin = origin
        self.speakerID = speakerID
        self.isUnclear = isUnclear
    }
}

/// Checks that a quote was really said.
///
/// This is what stands between a language model and the user. The model is asked to
/// copy the words a claim rests on, and ordinary code looks for them. Nothing the
/// model says about a meeting is shown unless its quote is found here.
///
/// The rule is strict and has to stay so. An earlier one accepted a quote when 85%
/// of its words matched, and a changed weekday, a changed name and a changed number
/// all fitted in the other 15%.
public enum EvidenceMatcher {

    private static let shortest = 3
    private static let mostLines = 3
    /// For a quote that runs over several lines. One line is one place, however long the
    /// recogniser made it.
    private static let longest: TimeInterval = 30
    /// Words that may be skipped, for the "um" the model leaves out.
    private static let skippable = 2

    public static func match(quote: String, in lines: [EvidenceLine]) -> Evidence? {
        let wanted = words(quote).map(\.plain)
        guard wanted.count >= shortest else { return nil }

        var said: [(plain: String, line: Int, range: Range<String.Index>)] = []
        for (index, line) in lines.enumerated() {
            said += words(line.text).map { ($0.plain, index, $0.range) }
        }
        guard said.count >= wanted.count else { return nil }

        for first in 0...(said.count - wanted.count) where said[first].plain == wanted[0] {
            var found = 1, skipped = 0, last = first
            while found < wanted.count, last + 1 < said.count {
                last += 1
                if said[last].plain == wanted[found] {
                    found += 1
                } else {
                    skipped += 1
                    if skipped > skippable || matters(said[last].plain) { break }
                }
            }
            guard found == wanted.count else { continue }
            let (start, at) = includingNot(first, last, in: said, lines)
            let used = Array(lines[said[start].line...said[at].line])
            guard used.count <= mostLines, used.allSatisfy({ $0.origin == used[0].origin }),
                  used.count == 1 || used[used.count - 1].end - used[0].start <= longest else { continue }
            return Evidence(lineIDs: used.map(\.id), quote: original(said[start...at], lines: lines),
                            start: used[0].start, end: used[used.count - 1].end, origin: used[0].origin)
        }
        return nil
    }

    // MARK: "Not"

    /// Whether some words were quoted without the "not" that belongs to them.
    public static func leftOutNot(_ quote: String, _ evidence: Evidence) -> Bool {
        plainWords(evidence.quote).count(where: denials.contains) > plainWords(quote).count(where: denials.contains)
    }

    /// Widens a quote that stops just short of a "not".
    ///
    /// "Move the launch to Monday" is word for word what was said, in "we will not move the
    /// launch to Monday". In Urdu and Hindi the "not" comes after.
    private static func includingNot(_ start: Int, _ at: Int, in said: [(plain: String, line: Int, range: Range<String.Index>)], _ lines: [EvidenceLine]) -> (Int, Int) {
        func isJoined(_ a: Int, _ b: Int) -> Bool {
            said[a].line == said[b].line && !lines[said[a].line].text[said[a].range.upperBound..<said[b].range.lowerBound].contains { ".,!?;:।۔؟،\n".contains($0) }
        }
        var from = start, to = at
        // With its own "I" or "we", a clause begins there, and a "not" before it is about
        // something else.
        if !subjects.contains(said[start].plain) {
            for index in stride(from: start - 1, through: max(0, start - 3), by: -1) where index >= 0 {
                guard isJoined(index, index + 1) else { break }
                if denials.contains(said[index].plain) { from = index; break }
                if subjects.contains(said[index].plain) { break }
            }
        }
        for index in at + 1..<max(at + 1, min(said.count, at + 3)) {
            guard isJoined(index - 1, index), !subjects.contains(said[index].plain) else { break }
            if denials.contains(said[index].plain) { to = index; break }
        }
        return (from, to)
    }

    /// Without "no" and "na", which are as often an answer or a "right?".
    private static let denials: Set<String> = Set("not never dont wont cant cannot didnt doesnt isnt arent wasnt shouldnt couldnt wouldnt nahi nahin mat نہیں مت नहीं मत".split(separator: " ").map { plain($0) })
    private static let subjects: Set<String> = Set("i we you he she they it im ill well main mein hum aap میں ہم آپ मैं हम आप".split(separator: " ").map { plain($0) })

    /// The words as they stand in the transcript, with their own punctuation.
    private static func original(_ words: ArraySlice<(plain: String, line: Int, range: Range<String.Index>)>,
                                 lines: [EvidenceLine]) -> String {
        Dictionary(grouping: words, by: \.line).sorted { $0.key < $1.key }.map { index, part in
            String(lines[index].text[part.first!.range.lowerBound..<part.last!.range.upperBound])
        }.joined(separator: " ")
    }

    // MARK: Words

    /// Splits text into words and spells each the way every keyboard would.
    public static func words(_ text: String) -> [(plain: String, range: Range<String.Index>)] {
        var words: [(String, Range<String.Index>)] = []
        var start: String.Index?
        for index in text.indices {
            if belongs(text[index]) {
                start = start ?? index
            } else if let from = start {
                words.append((plain(text[from..<index]), from..<index))
                start = nil
            }
        }
        if let from = start { words.append((plain(text[from...]), from..<text.endIndex)) }
        return words.filter { !$0.0.isEmpty }
    }

    public static func plainWords(_ text: String) -> [String] { words(text).map(\.plain) }

    private static func belongs(_ character: Character) -> Bool {
        character.unicodeScalars.contains { $0.properties.isAlphabetic || $0.properties.numericType != nil }
            || character == "'" || character == "’"
    }

    private static func plain(_ word: Substring) -> String {
        var out = ""
        for scalar in word.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
            switch scalar.value {
            case 0x64B...0x65F, 0x670, 0x27, 0x2019: continue            // vowel marks and apostrophes
            default: break
            }
            if scalar.properties.generalCategory == .format { continue }
            if scalar.properties.numericType == .decimal, let digit = scalar.properties.numericValue {
                out += String(Int(digit))
            } else {
                out.unicodeScalars.append(spellings[scalar] ?? scalar)
            }
        }
        return out
    }

    private static let spellings: [Unicode.Scalar: Unicode.Scalar] = [
        "ي": "ی", "ى": "ی", "ك": "ک", "ه": "ہ", "ة": "ہ", "أ": "ا", "إ": "ا",
    ]

    /// Words that change what a sentence means, and so may never be passed over.
    public static func matters(_ word: String) -> Bool {
        word.contains(where: \.isNumber) || weighty.contains(word)
    }

    private static let weighty: Set<String> = Set("""
        not no never dont wont cant cannot didnt doesnt isnt arent wasnt shouldnt couldnt wouldnt without unless except nahi nahin mat na
        نہیں مت نہ بغیر नहीं मत न बिना
        zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen
        nineteen twenty thirty forty fifty sixty seventy eighty ninety hundred thousand million billion lakh crore half quarter double
        ek do teen char paanch panch chhe che saat aath nau das bees pachas sau hazar hazaar
        ایک دو تین چار پانچ چھ سات آٹھ نو دس بیس تیس چالیس پچاس سو ہزار لاکھ کروڑ آدھا
        एक दो तीन चार पांच पाँच छह सात आठ नौ दस बीस तीस चालीस पचास सौ हज़ार हजार लाख करोड़ आधा
        monday tuesday wednesday thursday friday saturday sunday
        """.split(whereSeparator: \.isWhitespace).map { plain($0) })
}
