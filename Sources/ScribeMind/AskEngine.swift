import Foundation
import ScribeCore
import ScribeInsight

/// One sentence of an answer, with the words it rests on.
public struct AnswerLine: Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var text: String
    public var evidence: Evidence
    public var sessionID: UUID
    public var sessionTitle: String
    public var sessionDate: Date
}

public struct Answer: Sendable, Equatable {
    public var lines: [AnswerLine]
    public var notFound: Bool { lines.isEmpty }

    public static let notFoundText = "I could not find that in your meetings."
}

/// Answers questions from what was said, and from nothing else.
public struct AskEngine: Sendable {
    let model: any ThinkingModel
    /// Places looked at. More would not fit in one reading.
    private static let most = 24

    public init(model: any ThinkingModel) { self.model = model }

    struct Passage {
        var sessionID: UUID
        var title: String
        var date: Date
        var lines: [EvidenceLine]
        var score: Double
    }

    /// - Parameter only: one meeting to look in, or `nil` for all of them.
    public func ask(_ question: String, index: TranscriptIndex, insights: [MeetingInsights], only: UUID? = nil) async throws -> Answer {
        var words = Self.words(of: question)
        // The question is usually in English and the meeting often was not.
        struct Words: Decodable { var words: [String] }
        if let more = try? await model.ask(Words.self, system: Prompts.words, user: question, schema: Prompts.wordsSchema, window: 4_096) {
            words += more.words.prefix(12).flatMap(Self.words)
        }
        try Task.checkCancellation()
        let passages = Self.passages(for: words, index: index, insights: insights, only: only)
        guard !passages.isEmpty else { return Answer(lines: []) }

        let day = Date.FormatStyle(date: .complete, time: .omitted)
        let given = passages.enumerated().map { number, passage in
            "[\(number + 1)] \(passage.date.formatted(day)), \(Prompts.plain(passage.title)): " + passage.lines.map { Prompts.plain($0.text) }.joined(separator: " / ")
        }.joined(separator: "\n")
        struct Reply: Decodable { struct Line: Decodable { var text, quote: String; var source: Int }; var lines: [Line] }
        let user = "Today is \(Date().formatted(day)).\nQuestion: \(question)\n\n\(Prompts.open)\n\(given)\n\(Prompts.close)"
        let reply = try await model.ask(Reply.self, system: Prompts.ask, user: user, schema: Prompts.askSchema, window: 16_384)
        var answer = Answer(lines: reply.lines.prefix(4).compactMap { line in
            guard passages.indices.contains(line.source - 1) else { return nil }
            let passage = passages[line.source - 1]
            guard let evidence = EvidenceMatcher.match(quote: line.quote, in: passage.lines) else { return nil }
            return AnswerLine(text: line.text, evidence: evidence, sessionID: passage.sessionID, sessionTitle: passage.title, sessionDate: passage.date)
        })
        // The proof is read next to an English answer, so it is in English as well.
        let foreign = answer.lines.filter { $0.evidence.shown == nil }.map { (id: $0.id, text: $0.evidence.quote) }
        if !foreign.isEmpty, let english = try? await Translator(model: model).english(foreign) {
            for index in answer.lines.indices { if let text = english[answer.lines[index].id], !EnglishText.hasOtherLetters(text) { answer.lines[index].evidence.english = text } }
        }
        return answer
    }

    // MARK: Finding the places to look

    static func words(of text: String) -> [String] {
        var seen: Set<String> = []
        return EvidenceMatcher.plainWords(text).filter { $0.count > 1 && !filler.contains($0) && seen.insert($0).inserted }
    }

    static func passages(for words: [String], index: TranscriptIndex, insights: [MeetingInsights], only: UUID?) -> [Passage] {
        guard !words.isEmpty else { return [] }
        let folded = words.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let sounds = words.map { word -> String? in
            let sound = SoundSkeleton.wordKey(word)
            return sound.count >= 3 ? sound : nil
        }
        let entries = index.entries.values.filter { only == nil || $0.sessionID == only }

        // How many lines each word is in. A word that is everywhere says little.
        var matches: [(entry: UUID, line: Int, words: [Int])] = [], counts = [Int](repeating: 0, count: words.count)
        for entry in entries {
            for (offset, line) in entry.lines.enumerated() {
                let text = line.text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                let found = folded.indices.filter { text.contains(folded[$0]) || sounds[$0].map(line.sounds.contains) == true }
                guard !found.isEmpty else { continue }
                for word in found { counts[word] += 1 }
                matches.append((entry.sessionID, offset, found))
            }
        }
        let total = Double(max(1, entries.reduce(0) { $0 + $1.lines.count }))
        func weight(_ word: Int) -> Double { log(1 + total / Double(max(1, counts[word]))) }
        var scores: [UUID: [Int: Double]] = [:]
        for match in matches { scores[match.entry, default: [:]][match.line] = match.words.reduce(0) { $0 + weight($1) } }

        // Findings are in English whatever was spoken, so they lead to lines that the
        // words of the question never would.
        for meeting in insights where only == nil || meeting.sessionID == only {
            guard let entry = index.entries[meeting.sessionID] else { continue }
            for insight in meeting.insights where !insight.isDismissed {
                let text = Set(EvidenceMatcher.plainWords(insight.text + " " + (insight.duePhrase ?? "")))
                let shared = folded.filter(text.contains).count
                guard shared > 0 else { continue }
                for evidence in insight.evidence {
                    guard let line = entry.lines.lastIndex(where: { $0.mediaTime <= evidence.start + 0.01 }) else { continue }
                    scores[meeting.sessionID, default: [:]][line, default: 0] += Double(shared) * 4
                }
            }
        }

        var passages: [Passage] = []
        for (id, lines) in scores {
            guard let entry = index.entries[id] else { continue }
            var taken: Set<Int> = []
            for (line, score) in lines.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }) where !taken.contains(line) {
                let range = max(0, line - 2)...min(entry.lines.count - 1, line + 3)
                taken.formUnion(range)
                passages.append(Passage(sessionID: id, title: entry.title, date: entry.createdAt, lines: range.map { index in
                    let line = entry.lines[index], next = index + 1 < entry.lines.count ? entry.lines[index + 1].mediaTime : line.mediaTime + 5
                    return EvidenceLine(id: UUID(), text: line.text, start: line.mediaTime, end: min(max(next, line.mediaTime), line.mediaTime + 10),
                                        origin: line.kind == .screen ? .screen : .speech)
                }, score: score))
            }
        }
        // The most recent first among equals, since that is nearly always the one meant.
        return Array(passages.sorted { ($0.score, $0.date) > ($1.score, $1.date) }.prefix(most))
    }

    private static let filler: Set<String> = Set("""
        a an and the of to in on at for with from by is are was were be been do does did have has had will would can could should
        i me my we us our you your he she it they them this that these those there what when where who whom which why how about any
        said say says tell told talk talked discuss discussed mention mentioned meeting meetings please ka ki ke ko se me mein hai
        hain tha thi the kya kab kahan kaun kyun kaise aur ye yeh wo woh
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
