import Foundation
import ScribeCore
import ScribeInsight

/// What has been found so far, so that a reading stopped for a recording can carry
/// on instead of starting over.
public struct ReadingNotes: Codable, Sendable, Equatable {
    var fingerprint: String
    var modelID: String
    var parts: [String: [Insight]] = [:]
    var rest: [String: Rest] = [:]
    /// What was pointed at and could not be found in the words.
    var refused: [String: [String]]?
    var outline: [String: Outline.Part]?

    /// What became of the lines that led to nothing.
    struct Rest: Codable, Sendable, Equatable { var statuses: [UUID: CoverageSpan.Status]; var topics: [Topic] }
    struct Topic: Codable, Sendable, Equatable { var title: String; var seconds: TimeInterval }

    static func key(_ chapter: Chapter) -> String {
        "\(chapter.lines.first?.id.uuidString ?? "")-\(chapter.lines.last?.id.uuidString ?? "")"
    }
}

/// Reads a meeting and says what is in it.
///
/// The work is divided the way it is because of what models are good and bad at.
/// Finding things in a page of text, they are good at. Copying exactly, doing dates
/// and knowing when they are making something up, they are not. So the model points,
/// and everything it points at is checked by code before it counts.
public struct MeetingAnalyst: Sendable {
    let model: any ThinkingModel
    /// About five minutes of talk. Given a longer stretch the model finds the big
    /// things and passes over the small ones: on the same meetings it found 63% of
    /// what was there in one long part and 86% in short ones.
    var chapterTokens = 1_400
    var window = 12_288
    var calendar = Calendar.current
    /// What the user has said about findings before.
    public var taste = Taste()
    /// What the user wrote down during this meeting.
    public var notes: [Note] = []

    public init(model: any ThinkingModel) { self.model = model }

    /// Only the last question, for what has been read already. Used for measuring.
    public func judgeAgain(_ insights: MeetingInsights, people: [SessionPerson]) async throws -> MeetingInsights {
        var result = insights
        let verdicts = try await MeetingJudge(model: model).judge(insights.insights, outline: insights.outline, people: people, unclear: [], taste: taste)
        for index in result.insights.indices { result.insights[index].verdict = verdicts[result.insights[index].id] }
        return result
    }

    init(model: any ThinkingModel, chapterTokens: Int) {
        self.model = model
        self.chapterTokens = chapterTokens
    }

    /// Reads a whole meeting.
    ///
    /// - Parameters:
    ///   - notes: what an interrupted reading had already found.
    ///   - keep: given the notes each time a part is finished.
    ///   - progress: from 0 to 1, with words for what is happening.
    public func understand(_ meeting: MeetingText, id: UUID, fingerprint: String = "",
                           notes: ReadingNotes? = nil, keep: @escaping @Sendable (ReadingNotes) -> Void = { _ in },
                           progress: @escaping @Sendable (Double, String) -> Void = { _, _ in }) async throws -> MeetingInsights {
        let whole = meeting.condensingScreen(), (meeting, parts) = whole.joiningShortLines()
        let chapters = ChapterSplitter.split(lines: meeting.lines, targetTokens: chapterTokens)
        var found: [Insight] = [], read: [Chapter] = [], rest: [ReadingNotes.Rest] = [], refused: [String] = [], outlined: [Outline.Part] = [], failure: (any Error)?
        var notes = notes.flatMap { $0.fingerprint == fingerprint && $0.modelID == model.id ? $0 : nil }
            ?? ReadingNotes(fingerprint: fingerprint, modelID: model.id)
        var waiting = chapters.enumerated().map { (chapter: $1, part: $0, isHalf: false) }
        while !waiting.isEmpty {
            let (chapter, part, isHalf) = waiting.removeFirst()
            progress(0.8 * Double(part) / Double(chapters.count), "Reading part \(part + 1) of \(chapters.count)")
            let key = ReadingNotes.key(chapter)
            do {
                if notes.parts[key] == nil {
                    let first = try await extract(chapter, of: meeting)
                    let (here, unproven) = try await lookAgain(chapter, of: meeting, found: first.kept, refused: first.refused)
                    // Asked now, while the model still has this part in mind. Left to
                    // the end it would have to read every part again.
                    notes.rest[key] = try await accountFor(chapter, of: meeting, insights: here)
                    if let part = try await Outliner(model: model).part(chapter, record: Prompts.record(chapter.lines, people: meeting.people), window: window) {
                        notes.outline = (notes.outline ?? [:]).merging([key: part]) { $1 }
                    }
                    notes.parts[key] = here
                    notes.refused = (notes.refused ?? [:]).merging([key: unproven]) { $1 }
                    keep(notes)
                }
                if let part = notes.rest[key] { rest.append(part) }
                found += notes.parts[key] ?? []
                refused += notes.refused?[key] ?? []
                if let part = notes.outline?[key] { outlined.append(part) }
                read.append(chapter)
            } catch let error where !(error is CancellationError) {
                if case MindError.unavailable = error { throw error }
                if !isHalf, chapter.lines.count >= 12 {
                    let halves = ChapterSplitter.split(lines: chapter.lines, targetTokens: chapter.tokens * 6 / 10)
                    waiting.insert(contentsOf: halves.map { ($0, part, true) }, at: 0)
                } else {
                    // One part that could not be read is shown as such. The rest of
                    // the meeting is still worth having.
                    failure = error
                }
            }
            try Task.checkCancellation()
        }
        if read.isEmpty, let failure { throw failure }

        progress(0.82, "Putting it together")
        var insights = await InsightMerger.merge(found) { await isSame($0, $1) }
        try Task.checkCancellation()

        var statuses: [UUID: CoverageSpan.Status] = [:]
        for part in rest { statuses.merge(part.statuses) { a, b in a == .used ? a : b } }
        for id in insights.flatMap(\.evidence).flatMap(\.lineIDs) { statuses[id] = .used }
        var original: [UUID: CoverageSpan.Status] = [:]
        for (id, status) in statuses { for line in parts[id] ?? [] { original[line.id] = status } }

        progress(0.88, "Deciding what matters")
        let outline = try await Outliner(model: model).outline(outlined)
        let verdicts = try await MeetingJudge(model: model).judge(insights, outline: outline, people: meeting.people, unclear: Set(meeting.lines.filter(\.isUnclear).map(\.id)), taste: taste)
        for index in insights.indices {
            insights[index].verdict = verdicts[insights[index].id]
            // Somebody who wrote it down has decided that it matters.
            if insights[index].verdict == .trivial, self.notes.contains(where: { $0.isAbout(insights[index]) }) { insights[index].verdict = .real }
        }
        let filled = self.notes.isEmpty ? [] : try await NoteFiller(model: model).fill(self.notes, in: whole)

        progress(0.93, "Writing the brief")
        let unproven = Self.unproven(refused, beside: insights)
        let brief = try await brief(insights.filter { $0.verdict != .trivial }, people: meeting.people, refused: unproven)
        var summary = MeetingInsights(sessionID: id, transcriptFingerprint: fingerprint, modelID: model.id, brief: brief,
                                      insights: insights.map { Self.pointing($0, at: parts) }, alsoDiscussed: Self.subjects(rest.flatMap(\.topics)),
                                      coverage: CoverageMap.build(duration: whole.duration, lines: whole.lines, statuses: original, speech: whole.speech))
        summary.refused = unproven
        summary.outline = outline
        summary.notes = filled.isEmpty ? nil : filled
        summary.title = try await name(outline: outline, brief: brief)
        progress(0.97, "Putting it into English")
        return try await inEnglish(summary)
    }

    /// How many different things were refused. The same one is often pointed at in every look,
    /// and one that was proved in the end was not refused.
    private static func unproven(_ claims: [String], beside found: [Insight]) -> Int {
        var different: [String] = []
        for claim in claims where !found.contains(where: { InsightMerger.isAlike($0.text, claim) }) && !different.contains(where: { InsightMerger.isAlike($0, claim) }) { different.append(claim) }
        return different.count
    }

    /// Without the English a summary is still worth keeping, and it is asked for again when
    /// somebody looks at it.
    private func inEnglish(_ summary: MeetingInsights) async throws -> MeetingInsights {
        do { return try await Translator(model: model).summary(summary) } catch let error where !(error is CancellationError) { return summary }
    }

    /// Moves a finding's proof from the joined line it was found in to the lines that
    /// hold the very words, so that playing it plays them and little else.
    private static func pointing(_ insight: Insight, at parts: [UUID: [EvidenceLine]]) -> Insight {
        var insight = insight
        insight.evidence = insight.evidence.map { evidence in
            let lines = evidence.lineIDs.flatMap { parts[$0] ?? [] }
            guard lines.count > evidence.lineIDs.count else { return evidence }
            if let exact = EvidenceMatcher.match(quote: evidence.quote, in: lines) { return exact }
            var wide = evidence
            wide.lineIDs = lines.map(\.id)
            return wide
        }
        return insight
    }

    /// The few that were talked about longest, in the order they came up. A list of
    /// twenty-six is not something anybody reads.
    private static func subjects(_ all: [ReadingNotes.Topic]) -> [String] {
        var one: [ReadingNotes.Topic] = []
        for topic in all {
            if let same = one.firstIndex(where: { InsightMerger.isAlike($0.title, topic.title) }) { one[same].seconds += topic.seconds } else { one.append(topic) }
        }
        let kept = one.indices.sorted { one[$0].seconds > one[$1].seconds }.prefix(8).sorted()
        return kept.map { one[$0].title }
    }

    /// Looks again at whatever rested on one line, after the line was put right.
    ///
    /// The lines around it are read as if for the first time, and nothing else is
    /// touched, so this takes seconds where the whole meeting takes minutes.
    public func reread(_ lineID: UUID, in meeting: MeetingText, known: MeetingInsights, fingerprint: String) async throws -> MeetingInsights {
        let meeting = meeting.condensingScreen()
        guard let index = meeting.lines.firstIndex(where: { $0.id == lineID }) else { return known }
        let around = Array(meeting.lines[max(0, index - 6)...min(meeting.lines.count - 1, index + 6)])
        let chapter = Chapter(lines: around, tokens: 0)
        let first = try await extract(chapter, of: meeting).kept
        var found = try await lookAgain(chapter, of: meeting, found: first).found.filter { $0.evidence.contains { $0.lineIDs.contains(lineID) } }
        let old = known.insights.filter { $0.author == .local && $0.evidence.contains { $0.lineIDs.contains(lineID) } }
        // The same thing said better keeps its place and what was decided about it. One
        // that was not found again stays if its words are still there.
        let same = InsightMerger.pairs(old, with: found)
        for (index, one) in old.enumerated() {
            if let place = same[index] { found[place].id = one.id; found[place].state = one.state } else if one.evidence.contains(where: { EvidenceMatcher.match(quote: $0.quote, in: around) != nil }) { found.append(one) }
        }
        var fresh = known
        fresh.insights = known.insights.filter { one in !old.contains { $0.id == one.id } } + found
        fresh.transcriptFingerprint = fingerprint
        let gone = Set(old.map(\.id)).subtracting(fresh.insights.map(\.id))
        let changed = Set(old.map(\.id))
        if fresh.brief.contains(where: { !changed.isDisjoint(with: $0.insightIDs) }) || !gone.isEmpty {
            fresh.brief = try await brief(fresh.insights.filter { !$0.isDismissed && $0.verdict != .trivial }, people: meeting.people, refused: known.refused ?? 0)
        }
        return try await inEnglish(fresh)
    }

    // MARK: Finding

    struct Items: Decodable { var items: [Item] }
    struct Item: Decodable { var kind, text, quote: String; var owner, due: String? }

    /// What one chapter holds, after checking.
    func extract(_ chapter: Chapter, of meeting: MeetingText) async throws -> (kept: [Insight], refused: [String]) {
        let record = Prompts.record(chapter.lines, people: meeting.people)
        let reply = try await model.ask(Items.self, system: Prompts.system, user: "\(record)\n\n\(Prompts.extract)", schema: Prompts.itemSchema, window: window)
        return await check(reply.items, against: chapter, of: meeting, record: record)
    }

    private func lookAgain(_ chapter: Chapter, of meeting: MeetingText, found: [Insight], refused: [String] = []) async throws -> (found: [Insight], refused: [String]) {
        var found = found, refused = refused
        let record = Prompts.record(chapter.lines, people: meeting.people)
        for question in Prompts.looks {
            let list = found.isEmpty ? "(the list is empty)" : Prompts.list(found, people: meeting.people)
            let reply = try await model.ask(Items.self, system: Prompts.system, user: "\(record)\n\n\(question)\n\nThe list so far:\n\(list)",
                                            schema: Prompts.itemSchema, window: window)
            let checked = await check(reply.items, against: chapter, of: meeting, record: record)
            refused += checked.refused
            for new in checked.kept where !found.contains(where: { InsightMerger.isRepeat($0, new) }) { found.append(new) }
        }

        // "I will" can be seen without a model, so no promise has to depend on one
        // having noticed it.
        let unanswered = chapter.lines.indices.filter { index in
            let line = chapter.lines[index]
            guard line.origin == .speech, EvidenceMatcher.words(line.text).count >= 4 else { return false }
            return found.count { $0.kind == .commitment && $0.evidence.contains { $0.lineIDs.contains(line.id) } } < Self.timesIWill(line.text)
        }.map { $0 + 1 }
        if !unanswered.isEmpty {
            let list = found.isEmpty ? "(the list is empty)" : Prompts.list(found, people: meeting.people)
            let reply = try await model.ask(Items.self, system: Prompts.system, user: "\(record)\n\n\(Prompts.net(unanswered))\n\nThe list so far:\n\(list)",
                                            schema: Prompts.itemSchema, window: window)
            for item in reply.items {
                guard let new = verified(item, against: chapter, of: meeting), new.kind == .commitment, !found.contains(where: { InsightMerger.isRepeat($0, new) }) else { continue }
                found.append(new)
            }
        }
        return (found, refused)
    }

    private func check(_ items: [Item], against chapter: Chapter, of meeting: MeetingText,
                       record: String) async -> (kept: [Insight], refused: [String]) {
        var kept: [Insight] = [], doubtful: [Item] = []
        for item in items {
            if let insight = verified(item, against: chapter, of: meeting) { kept.append(insight) } else if InsightKind(rawValue: item.kind) != nil,
                // One whose words are there was left out for another reason, and has no
                // better words to find.
                EvidenceMatcher.match(quote: item.quote, in: chapter.lines) == nil { doubtful.append(item) }
        }
        guard !doubtful.isEmpty else { return (kept, []) }

        // Most refusals are a real thing with a carelessly copied quote, so the model
        // is asked once more for the exact words. If they are not there either, there
        // was nothing.
        struct Quotes: Decodable { struct One: Decodable { var number: Int; var quote: String }; var quotes: [One] }
        let claims = doubtful.enumerated().map { "\($0 + 1). \($1.text) You wrote: \($1.quote)" }.joined(separator: "\n")
        let again = try? await model.ask(Quotes.self, system: Prompts.system, user: "\(record)\n\n\(Prompts.quoteAgain)\n\n\(claims)",
                                         schema: Prompts.quoteSchema, window: window)
        var refused = Set(doubtful.indices)
        for one in again?.quotes ?? [] where doubtful.indices.contains(one.number - 1) {
            var item = doubtful[one.number - 1]
            // A different quote only supports the claim if it is about the same thing.
            guard supports(one.quote, claimed: item.quote) else { continue }
            item.quote = one.quote
            if let insight = verified(item, against: chapter, of: meeting) {
                kept.append(insight)
                refused.remove(one.number - 1)
            }
        }
        return (kept, refused.sorted().map { doubtful[$0].text })
    }

    /// Whether a corrected quote is a correction, and not another sentence that
    /// happens to be real. Without this, asking again would let the model attach any
    /// true line to an untrue claim.
    private func supports(_ quote: String, claimed: String) -> Bool {
        let real = SoundSkeleton.make(quote), first = SoundSkeleton.make(claimed)
        guard real.count >= 4, first.count >= 4 else { return false }
        let digits: (String) -> [Character] = { $0.filter(\.isNumber).map { $0 } }
        return digits(real) == digits(first) && SoundSkeleton.similarity(real, first) >= 0.7
    }

    private func verified(_ item: Item, against chapter: Chapter, of meeting: MeetingText) -> Insight? {
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var kind = InsightKind(rawValue: item.kind), !text.isEmpty,
              let evidence = EvidenceMatcher.match(quote: item.quote, in: chapter.lines) else { return nil }
        let cited = chapter.lines.indices.filter { evidence.lineIDs.contains(chapter.lines[$0].id) }
        guard let first = cited.first, let last = cited.last else { return nil }
        // What is on a screen supports what is said about it. By itself it is not news.
        if evidence.origin == .screen, !meeting.isSpokenAbout(evidence) { return nil }

        if kind == .commitment || kind == .decision, OrderToMachine.isOne(evidence.quote, in: chapter.lines[first...last].map(\.text).joined(separator: " ")) { return nil }

        var owner: String?
        if kind == .commitment {
            if Self.isMaybe(evidence.quote) { kind = .idea } else if cited.count == 1, let speaker = chapter.lines[first].speakerID, Self.saysIWill(evidence.quote) {
                // Whoever said "I will" is the one who will. The model gets this
                // wrong when the sentence names somebody else as well.
                owner = meeting.people.first { $0.id == speaker }?.id
            } else if evidence.origin == .speech, let name = item.owner?.lowercased().trimmingCharacters(in: .whitespaces) {
                owner = meeting.people.first { $0.displayName.lowercased() == name || $0.id == name }?.id
            }
        }
        // Said in the quote or right beside it, or not said.
        var due = item.due?.trimmingCharacters(in: .whitespacesAndNewlines)
        let around = chapter.lines[max(0, first - 1)...min(chapter.lines.count - 1, last + 1)].map(\.text).joined(separator: " ")
        let saidAt = meeting.date(of: evidence.start)
        let isPromise = kind == .commitment, sentence = chapter.lines[first...last].map(\.text).joined(separator: " ")
        if let phrase = due, !phrase.isEmpty, !Self.says(around, phrase) { due = SpokenDate.phrase(in: sentence, isPromise: isPromise) }
        // Asked for a time, the model sometimes gives whatever stood beside the promise.
        if let phrase = due, !SpokenDate.isAboutTime(phrase) { due = SpokenDate.phrase(in: evidence.quote, isPromise: isPromise) }
        func day(_ phrase: String) -> Date? { SpokenDate.resolve(phrase, saidAt: saidAt, calendar: calendar, promisedIn: isPromise ? sentence : nil) }
        // "Before lunch" is an hour of a day that the same sentence names.
        if let phrase = due, day(phrase) == nil, SpokenDate.week(phrase, saidAt: saidAt, calendar: calendar) == nil, let day = SpokenDate.phrase(in: evidence.quote, isPromise: isPromise) { due = day }

        // "Move the launch to Monday" rests on nothing when what was said was "we will not
        // move the launch to Monday". It is shown with the whole quote, as something to
        // listen to.
        let isDenied = (kind == .commitment || kind == .decision) && EvidenceMatcher.leftOutNot(item.quote, evidence)
        let certainty: Certainty = isDenied || chapter.lines[first...last].contains(where: \.isUnclear) ? .unclear : .likely
        return Insight(kind: kind, text: text, ownerID: owner, duePhrase: due,
                       dueDate: due.flatMap(day),
                       evidence: [evidence], certainty: certainty)
    }

    private static func says(_ text: String, _ phrase: String) -> Bool {
        let said = EvidenceMatcher.plainWords(text), wanted = EvidenceMatcher.plainWords(phrase)
        guard !wanted.isEmpty, said.count >= wanted.count else { return false }
        return (0...(said.count - wanted.count)).contains { Array(said[$0..<$0 + wanted.count]) == wanted }
    }

    /// "We should probably" is not "I will", however the model files it.
    private static func isMaybe(_ quote: String) -> Bool {
        let text = " " + EvidenceMatcher.plainWords(quote).joined(separator: " ") + " "
        let firm = [" i will ", " ill ", " we will ", " well do ", " i can do ", " let me "].contains { text.contains($0) }
        return !firm && [" should probably ", " could maybe ", " maybe we ", " might want to ", " we should some day ", " some day ",
                         " it would be nice "].contains { text.contains($0) }
    }

    /// How many times somebody says that they will do something. Two in one breath are two
    /// promises.
    static func timesIWill(_ text: String) -> Int {
        guard saysIWill(text) else { return 0 }
        let words = EvidenceMatcher.plainWords(text), all = " " + words.joined(separator: " ") + " "
        let said = [" i will ", " ill ", " i shall ", " i am going to ", " im going to "].reduce(0) { $0 + all.components(separatedBy: $1).count - 1 }
        return max(1, said, words.count(where: isFuture))
    }

    /// "Kar dunga" and its spellings.
    private static func isFuture(_ word: String) -> Bool {
        if ["unga", "ungi", "oonga", "oongi"].contains(where: word.hasSuffix) { return true }
        // Compared by code point, because in Hindi the nasal and the letter
        // before it are one character to Swift.
        let end = word.unicodeScalars.suffix(3).map(\.value)
        return end.count == 3 && [0x901, 0x902].contains(end[0]) && end[1] == 0x917 && [0x93E, 0x940].contains(end[2])
    }

    private static func saysIWill(_ quote: String) -> Bool {
        let words = EvidenceMatcher.plainWords(quote), text = " " + words.joined(separator: " ") + " "
        if [" i will ", " ill ", " i can ", " i shall ", " let me ", " i am going to ", " im going to "].contains(where: text.contains) { return true }
        // "Main ... kar dunga" and its spellings: the pronoun and a future ending.
        guard words.contains(where: ["main", "mein", "میں", "मैं"].contains) else { return false }
        return words.contains(where: isFuture) || ["ں گا ", "ں گی "].contains(where: text.contains)
    }

    private func isSame(_ a: Insight, _ b: Insight) async -> Bool {
        struct Same: Decodable { var same: String }
        func describe(_ insight: Insight) -> String { "\(insight.text) (\(insight.duePhrase ?? "no date")) Said: \(insight.evidence.first?.quote ?? "")" }
        let reply = try? await model.ask(Same.self, system: Prompts.same, user: "First: \(describe(a))\nSecond: \(describe(b))",
                                         schema: Prompts.sameSchema, window: 4_096)
        return reply?.same == "yes"
    }

    // MARK: The rest

    /// Says what became of every line, so that nothing disappears.
    private func accountFor(_ chapter: Chapter, of meeting: MeetingText, insights: [Insight]) async throws -> ReadingNotes.Rest {
        struct Run: Decodable { var from, to: Int; var what: String; var title: String? }
        struct Rest: Decodable { var runs: [Run] }
        var statuses: [UUID: CoverageSpan.Status] = [:], topics: [ReadingNotes.Topic] = []
        for id in insights.flatMap(\.evidence).flatMap(\.lineIDs) { statuses[id] = .used }
        let left = chapter.lines.enumerated().filter { $1.origin == .speech && statuses[$1.id] == nil }.map { $0.offset + 1 }
        guard !left.isEmpty else { return .init(statuses: statuses, topics: []) }
        let user = """
            \(Prompts.record(chapter.lines, people: meeting.people))

            \(Prompts.rest)

            Findings:
            \(insights.isEmpty ? "(none)" : Prompts.list(insights, people: meeting.people))

            Lines to account for: \(left.map(String.init).joined(separator: ", "))
            """
        let reply: Rest
        do { reply = try await model.ask(Rest.self, system: Prompts.system, user: user, schema: Prompts.restSchema, window: window) } catch let error as MindError {
            if case .unavailable = error { throw error }
            // Left unaccounted for, which is what it is.
            return .init(statuses: statuses, topics: [])
        }
        for run in reply.runs where run.from <= run.to && run.from <= chapter.lines.count {
            let lines = chapter.lines[(max(1, run.from) - 1)..<max(1, min(run.to, chapter.lines.count))].filter { statuses[$0.id] == nil }
            guard !lines.isEmpty else { continue }
            for line in lines { statuses[line.id] = run.what == "small_talk" ? .smallTalk : .used }
            let title = run.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // A passing remark is not a subject.
            if run.what == "other", !title.isEmpty, lines.map({ EvidenceMatcher.words($0.text).count }).reduce(0, +) >= 8 {
                topics.append(.init(title: title, seconds: lines.reduce(0) { $0 + $1.end - $1.start }))
            }
        }
        return .init(statuses: statuses, topics: topics)
    }

    // MARK: The brief

    public static let nothing = "Nothing was decided or promised in this meeting."

    static func unsure(_ count: Int) -> String {
        count == 1 ? "Scribe found one thing that may matter, but is not sure it heard it right." : "Scribe found \(count) things that may matter, but is not sure it heard them right."
    }

    /// Written from what was found and never from the meeting itself, so that it has
    /// nothing to misremember.
    func brief(_ insights: [Insight], people: [SessionPerson], refused: Int = 0) async throws -> [BriefLine] {
        // The user's own promises first, then what was settled, then the rest.
        let order: [InsightKind] = [.decision, .commitment, .risk, .openQuestion, .disagreement, .keyFact, .idea]
        let ranked = insights.filter { $0.certainty != .unclear && $0.isProminent }.sorted { a, b in
            func rank(_ insight: Insight) -> (Int, Int, TimeInterval) {
                let mine = insight.kind == .commitment && people.first { $0.id == insight.ownerID }?.isUser == true
                return (mine ? 0 : 1, order.firstIndex(of: insight.kind)!, insight.firstHeard)
            }
            return rank(a) < rank(b)
        }
        let weighty: Set<InsightKind> = [.decision, .commitment, .risk, .openQuestion]
        guard ranked.contains(where: { weighty.contains($0.kind) }) else {
            // "Nothing was decided" is a claim about the meeting, and it is only made when
            // nothing stands against it.
            let unsure = insights.filter { weighty.contains($0.kind) }
            if !unsure.isEmpty { return [BriefLine(text: Self.unsure(unsure.count), insightIDs: unsure.map(\.id))] }
            return [BriefLine(text: refused > 0 ? MeetingInsights.unproven(refused) : Self.nothing, insightIDs: [])]
        }
        struct Lines: Decodable { struct Line: Decodable { var text: String; var from: [Int] }; var lines: [Line] }
        let given = Array(ranked.prefix(40))
        let reply = try? await model.ask(Lines.self, system: Prompts.brief, user: Prompts.list(given, people: people),
                                         schema: Prompts.briefSchema, window: window)
        try Task.checkCancellation()
        let written = (reply?.lines ?? []).prefix(5).compactMap { line -> BriefLine? in
            let cited = line.from.filter { given.indices.contains($0 - 1) }.map { given[$0 - 1] }
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cited.isEmpty, !text.isEmpty, Self.isGrounded(text, in: cited, people: people) else { return nil }
            return BriefLine(text: text, insightIDs: cited.map(\.id))
        }
        if !written.isEmpty { return Array(written) }
        // The findings themselves are a brief, if a plain one.
        return given.prefix(3).map { BriefLine(text: $0.text, insightIDs: [$0.id]) }
    }

    /// What to call it, from what it was about. `nil` when there is nothing good to call it.
    func name(outline: Outline?, brief: [BriefLine]) async throws -> String? {
        let parts = (outline?.parts ?? []).filter { !$0.isChat }.prefix(12).map { "- \($0.title): \($0.gist)" }
        let lines = brief.filter { !$0.insightIDs.isEmpty }.map { "- \($0.text)" }
        guard !parts.isEmpty || !lines.isEmpty else { return nil }
        let source = "What it was about:\n\(parts.joined(separator: "\n"))\n\nWhat came of it:\n\(lines.joined(separator: "\n"))"
        struct Reply: Decodable { var name: String }
        let reply = try? await model.ask(Reply.self, system: Prompts.name, user: source, schema: Prompts.nameSchema, window: 4_096)
        try Task.checkCancellation()
        return reply.flatMap { MeetingName.accepted($0.name, from: source) }
    }

    /// No number, day or name that is not in what the sentence rests on.
    static func isGrounded(_ text: String, in cited: [Insight], people: [SessionPerson]) -> Bool {
        // "You" is a claim about whose job it is, so it has to be the user's own.
        if !Set(EvidenceMatcher.plainWords(text)).isDisjoint(with: ["you", "your", "yours", "youll", "yourself"]) {
            let promises = cited.filter { $0.kind == .commitment }
            guard !promises.isEmpty, promises.count == cited.count, promises.allSatisfy({ promise in
                people.first { $0.id == promise.ownerID }?.isUser == true
            }) else { return false }
        }
        if !Set(EvidenceMatcher.plainWords(text)).isDisjoint(with: ["someone", "somebody"]), cited.contains(where: { $0.ownerID != nil }) { return false }
        let source = cited.map { insight in
            ([insight.text, insight.duePhrase ?? ""] + insight.evidence.map(\.quote) + insight.history.flatMap { [$0.from, $0.to] }
                + [insight.ownerID.flatMap { id in people.first { $0.id == id }?.displayName } ?? ""]).joined(separator: " ")
        }.joined(separator: " ")
        let known = Set(EvidenceMatcher.plainWords(source))
        for (index, word) in EvidenceMatcher.words(text).enumerated() where !known.contains(word.plain) {
            if EvidenceMatcher.matters(word.plain) { return false }
            // A capital in the middle of a sentence is a name.
            if index > 0, text[word.range].first?.isUppercase == true, word.plain != "i" { return false }
        }
        return true
    }
}
