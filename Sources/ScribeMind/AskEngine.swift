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
    /// Finds places by what they mean. `nil` on a Mac without the model for it, and then the
    /// words alone have to do.
    var meaning: MeaningIndex?
    /// Places looked at. More would not fit in one reading.
    private static let most = 24

    public init(model: any ThinkingModel, meaning: MeaningIndex? = nil) { self.model = model; self.meaning = meaning }

    struct Passage {
        var sessionID: UUID
        var title: String
        var date: Date
        var lines: [EvidenceLine]
        var score: Double
    }

    /// Who was in which meeting, and who said which line, where that is known.
    public struct Voices: Sendable {
        public var names: [UUID: [String]] = [:]
        public var lines: [UUID: [TimeInterval: String]] = [:]
        public init() {}
        public init(_ sessions: [Session]) {
            for session in sessions {
                let named = Dictionary((session.people ?? []).compactMap { person in person.name.map { (person.id, $0) } }, uniquingKeysWith: { a, _ in a })
                let all = Array(Set(named.values).union(session.invited ?? [])).sorted()
                if !all.isEmpty { names[session.id] = all }
                if !named.isEmpty { lines[session.id] = Dictionary(session.transcript.compactMap { line in line.speakerID.flatMap { named[$0] }.map { (line.startMediaTime, $0) } }, uniquingKeysWith: { a, _ in a }) }
            }
        }
        public var everybody: [String] { Array(Set(names.values.joined())).sorted() }
    }

    /// - Parameters:
    ///   - only: one meeting to look in, or `nil` for all of them.
    ///   - earlier: the questions before this one, oldest first.
    public func ask(_ question: String, index: TranscriptIndex, insights: [MeetingInsights], only: UUID? = nil, earlier: [String] = [], voices: Voices = Voices(), now: Date = Date()) async throws -> Answer {
        var question = question
        if !earlier.isEmpty, AskScope.leansOnEarlier(question) {
            struct Whole: Decodable { var question: String }
            let before = earlier.suffix(3).enumerated().map { "\($0 + 1). \(Prompts.plain($1))" }.joined(separator: "\n")
            if let whole = try? await model.ask(Whole.self, system: Prompts.followUp, user: "Earlier questions:\n\(before)\n\nNow: \(Prompts.plain(question))", schema: Prompts.followUpSchema, window: 4_096),
               !whole.question.trimmingCharacters(in: .whitespaces).isEmpty { question = whole.question }
            try Task.checkCancellation()
        }
        let scope = AskScope.read(question, people: voices.everybody, now: now)
        let words = Self.words(of: scope.people.isEmpty && scope.dates == nil ? question : scope.rest.joined(separator: " "))
        // Where places are found by what they mean, looking for other words first takes ten
        // seconds and finds nothing more. It is done when nothing was found.
        if let meaning, await meaning.count > 0 {
            let answer = try await answer(question, words: words, index: index, insights: insights, only: only, scope: scope, voices: voices)
            if !answer.notFound { return answer }
            try Task.checkCancellation()
        }
        // The question is usually in English and the meeting often was not.
        struct Words: Decodable { var words: [String] }
        let more = try? await model.ask(Words.self, system: Prompts.words, user: question, schema: Prompts.wordsSchema, window: 4_096)
        try Task.checkCancellation()
        return try await answer(question, words: words + (more?.words.prefix(12).flatMap(Self.words) ?? []), index: index, insights: insights, only: only, scope: scope, voices: voices)
    }

    private func answer(_ question: String, words: [String], index: TranscriptIndex, insights: [MeetingInsights], only: UUID?, scope: AskScope, voices: Voices) async throws -> Answer {
        let passages = Self.passages(for: words, index: index, insights: insights, only: only, scope: scope, voices: voices, meant: await meant(question, index: index, only: only, scope: scope))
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

    /// The places that mean what was asked. Without an answer from the model there are none,
    /// and the words are searched as before.
    private func meant(_ question: String, index: TranscriptIndex, only: UUID?, scope: AskScope) async -> [MeaningIndex.Place] {
        guard let meaning else { return [] }
        let meetings = only.map { [$0] } ?? scope.dates.map { dates in Set(index.entries.values.filter { dates.contains($0.createdAt) }.map(\.sessionID)) }
        return (try? await meaning.search(question, in: meetings, limit: 30)) ?? []
    }

    /// The passages that would be looked at for a question, best first. For measuring.
    public func places(for question: String, index: TranscriptIndex, insights: [MeetingInsights], now: Date = Date(), asksForWords: Bool = true) async -> [String] {
        let scope = AskScope.read(question, people: [], now: now)
        struct Words: Decodable { var words: [String] }
        var words = Self.words(of: question)
        if asksForWords, let more = try? await model.ask(Words.self, system: Prompts.words, user: question, schema: Prompts.wordsSchema, window: 4_096) { words += more.words.prefix(12).flatMap(Self.words) }
        return Self.passages(for: words, index: index, insights: insights, only: nil, scope: scope, meant: await meant(question, index: index, only: nil, scope: scope)).map { $0.lines.map(\.text).joined(separator: "\n") }
    }

    static func words(of text: String) -> [String] {
        var seen: Set<String> = []
        return EvidenceMatcher.plainWords(text).filter { $0.count > 1 && !filler.contains($0) && seen.insert($0).inserted }
    }

    static func passages(for words: [String], index: TranscriptIndex, insights: [MeetingInsights], only: UUID?, scope: AskScope = AskScope(), voices: Voices = Voices(), meant: [MeaningIndex.Place] = []) -> [Passage] {
        // "What did I promise last week?" has no other word in it to look for.
        guard !words.isEmpty || scope.dates != nil || !scope.people.isEmpty || !meant.isEmpty else { return [] }
        let folded = words.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let sounds = words.map { word -> String? in
            let sound = SoundSkeleton.wordKey(word)
            return sound.count >= 3 ? sound : nil
        }
        func isMeant(_ entry: TranscriptIndex.Entry) -> Bool {
            (only == nil || entry.sessionID == only) && scope.dates.map { $0.contains(entry.createdAt) } ?? true
        }
        // Somebody who was there, or who was talked about.
        func isBy(_ id: UUID, _ line: TranscriptIndex.Line) -> Bool {
            guard !scope.people.isEmpty else { return false }
            if let name = voices.lines[id]?[line.mediaTime], scope.people.contains(name) { return true }
            let said = Set(EvidenceMatcher.plainWords(line.text))
            return scope.people.contains { !Set(EvidenceMatcher.plainWords($0).filter { $0.count > 2 }).isDisjoint(with: said) }
        }
        let entries = index.entries.values.filter(isMeant)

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
        if !scope.people.isEmpty {
            for entry in entries {
                for (offset, line) in entry.lines.enumerated() where isBy(entry.sessionID, line) {
                    // By the right person and about the right thing is worth far more than either.
                    let now = scores[entry.sessionID]?[offset] ?? 0
                    if now > 0 { scores[entry.sessionID]![offset] = now * 2.5 } else if words.isEmpty { scores[entry.sessionID, default: [:]][offset] = 1 }
                }
            }
        }

        // Findings are in English whatever was spoken, so they lead to lines that the
        // words of the question never would.
        for meeting in insights where only == nil || meeting.sessionID == only {
            guard let entry = index.entries[meeting.sessionID], isMeant(entry) else { continue }
            for insight in meeting.insights where !insight.isDismissed && insight.verdict != .misheard {
                let text = Set(EvidenceMatcher.plainWords(insight.text + " " + (insight.duePhrase ?? "")))
                // With no word to look for, what mattered in that time is the answer.
                let shared = words.isEmpty ? (insight.isProminent ? 1 : 0) : folded.filter(text.contains).count
                guard shared > 0 else { continue }
                for evidence in insight.evidence {
                    guard let line = entry.lines.lastIndex(where: { $0.mediaTime <= evidence.start + 0.01 }) else { continue }
                    scores[meeting.sessionID, default: [:]][line, default: 0] += Double(shared) * 4
                }
            }
        }

        // What means the same counts as much as the best of the words, and less the further down
        // it is. Where both agree, they add up. A place found only by its sound has other words
        // written in it, which would prove nothing.
        let best = scores.values.flatMap(\.values).max() ?? 1
        for (rank, place) in meant.filter({ !$0.isBySound }).prefix(20).enumerated() {
            guard let entry = index.entries[place.sessionID], isMeant(entry) else { continue }
            let here = entry.lines.indices.filter { entry.lines[$0].kind == .speech && entry.lines[$0].mediaTime >= place.start - 0.05 && entry.lines[$0].mediaTime < max(place.end, place.start + 0.1) }
            guard let line = here.max(by: { (scores[place.sessionID]?[$0] ?? 0, entry.lines[$0].text.count) < (scores[place.sessionID]?[$1] ?? 0, entry.lines[$1].text.count) }) else { continue }
            scores[place.sessionID, default: [:]][line, default: 0] += best * (1 - Double(rank) / 20)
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
