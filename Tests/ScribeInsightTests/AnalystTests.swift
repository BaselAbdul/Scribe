import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight
@testable import ScribeMind

/// Reading a whole meeting.
@Suite("MeetingAnalyst")
struct AnalystTests {

    static let meeting = Sample.meeting([
        ("speaker-1", "Good morning, how was the weekend?"),
        ("you", "I will send the revised plan by Thursday."),
        ("speaker-1", "We decided to ship on Monday."),
        ("speaker-2", "The login page is slow when many people join."),
        ("you", "The office plants need water."),
    ])

    /// Answers each kind of question by looking at what is being asked.
    static func model(first: [String], missing: [[String]] = [], brief: String = "{\"lines\":[]}",
                      rest: String = "{\"runs\":[]}", calls: Counter = Counter()) -> Scripted {
        Scripted { system, _ in
            if system.contains(Prompts.missingMark) {
                let round = calls.add("missing") - 1
                return Sample.items(round < missing.count ? missing[round] : [])
            }
            if system.contains(Prompts.briefMark) { calls.add("brief"); return brief }
            if system.contains(Prompts.restMark) { calls.add("rest"); return rest }
            if system.contains(Prompts.sameMark) { calls.add("same"); return "{\"same\":\"no\"}" }
            if system.contains(Prompts.partMark) { calls.add("part"); return Sample.part }
            if system.contains(Prompts.judgeMark) { calls.add("judge"); return #"{"verdicts":[]}"# }
            calls.add("first")
            return Sample.items(first)
        }
    }

    static let plan = Sample.item("commitment", "Send the revised plan", "I will send the revised plan by Thursday", owner: "You", due: "by Thursday")
    static let ship = Sample.item("decision", "Ship on Monday", "We decided to ship on Monday")
    static let slow = Sample.item("risk", "Login is slow under load", "The login page is slow when many people join")

    @Test("What the first look missed, the second finds")
    func secondLook() async throws {
        let calls = Counter()
        let result = try await MeetingAnalyst(model: Self.model(first: [Self.plan], missing: [[Self.ship], [Self.slow]], calls: calls))
            .understand(Self.meeting, id: UUID())
        #expect(Set(result.insights.map(\.kind)) == [.commitment, .decision, .risk])
        #expect(calls["missing"] == 2)
    }

    /// Asking the same model the same thing gets the same answer. Asking for
    /// something else is what finds more.
    @Test("The second look is for promises and the third for everything else")
    func differentLooks() async throws {
        let seen = Counter()
        _ = try await MeetingAnalyst(model: Scripted { system, _ in
            if system.contains(Prompts.missingMark) { seen.add(system.contains(Prompts.promisesOnly) ? "promises" : "rest") }
            return system.contains(Prompts.restMark) ? #"{"runs":[]}"# : system.contains(Prompts.briefMark) ? #"{"lines":[]}"# : #"{"items":[]}"#
        }).understand(Self.meeting, id: UUID())
        #expect(seen["promises"] == 1 && seen["rest"] == 1)
    }

    /// The one thing that must not be missed is somebody saying "I will", and that
    /// can be seen without a model.
    @Test("A line where somebody says \"I will\" and nothing came of it is asked about by number")
    func safetyNet() async throws {
        let calls = Counter()
        let result = try await MeetingAnalyst(model: Scripted { all, user in
            if user.contains(Prompts.netMark) {
                calls.add("net")
                if user.contains("lines: 2\n") { calls.add("right line") }
                return Sample.items([Self.plan])
            }
            return all.contains(Prompts.restMark) ? #"{"runs":[]}"# : all.contains(Prompts.briefMark) ? #"{"lines":[]}"# : #"{"items":[]}"#
        }).understand(Self.meeting, id: UUID())
        #expect(calls["net"] == 1 && calls["right line"] == 1)
        #expect(result.insights.map(\.kind) == [.commitment])
    }

    @Test("When every such line is already a promise, nothing more is asked")
    func netNotNeeded() async throws {
        let calls = Counter()
        let model = Self.model(first: [Self.plan], calls: calls)
        _ = try await MeetingAnalyst(model: Scripted { all, user in
            if user.contains(Prompts.netMark) { calls.add("net") }
            return try model.answer(all, user)
        }).understand(Self.meeting, id: UUID())
        #expect(calls["net"] == 0)
    }

    @Test("Finding the same thing again is finding nothing")
    func repeatsAreNothingNew() async throws {
        let calls = Counter()
        let result = try await MeetingAnalyst(model: Self.model(first: [Self.plan], missing: [[Self.plan], [Self.plan]], calls: calls))
            .understand(Self.meeting, id: UUID())
        #expect(result.insights.count == 1 && calls["missing"] == 2)
    }

    // MARK: The brief

    @Test("A sentence of the brief must rest on something found")
    func briefIsGrounded() async throws {
        let brief = """
        {"lines":[{"text":"You will send the revised plan by Thursday.","from":[1]},
                  {"text":"The launch is on Monday.","from":[2]},
                  {"text":"Everyone was happy.","from":[]},
                  {"text":"Forty people attended.","from":[2]},
                  {"text":"The launch is on Tuesday.","from":[2]},
                  {"text":"Ravi approved the launch on Monday.","from":[2]},
                  {"text":"Something else.","from":[9]}]}
        """
        let result = try await MeetingAnalyst(model: Self.model(first: [Self.plan, Self.ship], brief: brief)).understand(Self.meeting, id: UUID())
        #expect(result.brief.map(\.text) == ["You will send the revised plan by Thursday.", "The launch is on Monday."])
        #expect(result.brief.allSatisfy { !$0.insightIDs.isEmpty })
    }

    /// The first real run told the user to send an email that somebody else had
    /// promised. Being wrong about whose job it is, is the worst thing a brief can do.
    @Test("It never says \"you\" about what somebody else promised")
    func youMeansYou() async throws {
        let theirs = Sample.item("commitment", "Fix the login page", "The login page is slow when many people join", owner: "Sana")
        let brief = """
        {"lines":[{"text":"You must fix the login page.","from":[2]},{"text":"You decided to ship on Monday.","from":[3]},
                  {"text":"You will send the revised plan and fix the login page.","from":[1,2]},
                  {"text":"Sana will fix the login page.","from":[2]},{"text":"You will send the revised plan.","from":[1]}]}
        """
        let result = try await MeetingAnalyst(model: Self.model(first: [Self.plan, theirs, Self.ship], brief: brief)).understand(Self.meeting, id: UUID())
        #expect(result.brief.map(\.text) == ["Sana will fix the login page.", "You will send the revised plan."])
    }

    @Test("A meeting with nothing in it says so, and the model is not asked to pad it")
    func nothingHappened() async throws {
        let calls = Counter()
        let result = try await MeetingAnalyst(model: Self.model(first: [], calls: calls)).understand(Self.meeting, id: UUID())
        #expect(result.brief.map(\.text) == ["Nothing was decided or promised in this meeting."])
        #expect(calls["brief"] == 0)
    }

    /// "Nothing was decided" is a claim about the meeting. When things were noticed and only
    /// their words could not be found, it is a false one.
    @Test("It never says nothing was decided when something could not be checked")
    func refusedIsNotNothing() async throws {
        let five = ["Ship it on Tuesday", "Hire a designer", "Cancel the Pune office", "Raise the price", "Call the bank"].map { Sample.item("decision", $0, "\($0) was never said") }
        // The same five again in the second look are still five things.
        let result = try await MeetingAnalyst(model: Self.model(first: five, missing: [five])).understand(Self.meeting, id: UUID())
        #expect(result.insights.isEmpty && result.refused == 5)
        #expect(result.brief.map(\.text) == ["Scribe noticed 5 things but could not find the exact words for them. The transcript may be unclear."])
        #expect(result.brief.allSatisfy { !$0.text.contains("Nothing was decided") })
    }

    @Test("Something refused at first and proved later was not refused")
    func provedLater() async throws {
        let wrong = Sample.item("decision", "Ship on Monday", "the ship leaves on a Monday")
        let result = try await MeetingAnalyst(model: Self.model(first: [wrong], missing: [[Self.ship]])).understand(Self.meeting, id: UUID())
        #expect(result.insights.count == 1 && result.refused == 0)
    }

    @Test("When all that matters was badly heard, it says that")
    func badlyHeard() async throws {
        let meeting = Sample.meeting([("speaker-1", "We decided to ship on Monday."), ("you", "The office plants need water.")], unclear: [0])
        let result = try await MeetingAnalyst(model: Self.model(first: [Self.ship])).understand(meeting, id: UUID())
        #expect(result.brief.map(\.text) == ["Scribe found one thing that may matter, but is not sure it heard it right."])
    }

    @Test("Lines are joined into something short enough to be played", arguments: [(1.0, 13), (4.0, 5)])
    func joinedLinesAreShort(length: Double, most: Int) {
        let meeting = MeetingText(lines: (0..<40).map { EvidenceLine(id: UUID(), text: "a b", start: Double($0) * (length + 1), end: Double($0) * (length + 1) + length, origin: .speech, speakerID: "you") },
                                  people: Sample.people, duration: 200, startedAt: .now, speech: nil)
        let (text, parts) = meeting.joiningShortLines()
        #expect(text.lines.allSatisfy { $0.end - $0.start <= 25 })
        #expect(parts.values.map(\.count).max() == most)
    }

    @Test("It never says somebody when it knows who")
    func namesPeople() async throws {
        let brief = #"{"lines":[{"text":"Someone must send the revised plan.","from":[1]},{"text":"The launch is on Monday.","from":[2]}]}"#
        let result = try await MeetingAnalyst(model: Self.model(first: [Self.plan, Self.ship], brief: brief)).understand(Self.meeting, id: UUID())
        #expect(result.brief.map(\.text) == ["The launch is on Monday."])
    }

    /// The model has already read the meeting when the second question comes. Put the
    /// other way round, it reads the whole thing again for every question.
    @Test("Every question about a part begins with the same words, so it is read once")
    func sharedBeginning() async throws {
        nonisolated(unsafe) var asked: [String] = []
        let lock = NSLock()
        _ = try await MeetingAnalyst(model: Scripted { all, user in
            lock.withLock { asked.append(all) }
            return all.contains(Prompts.partMark) ? Sample.part : all.contains(Prompts.restMark) ? #"{"runs":[]}"# : #"{"items":[]}"#
        }).understand(Self.meeting, id: UUID())
        let shared = asked.filter { $0.contains(Prompts.open) }
        // First look, two more, the net, what is left, and what it was about.
        #expect(shared.count == 6)
        let beginning = shared[0].components(separatedBy: Prompts.close + "\n")[0]
        #expect(shared.allSatisfy { $0.hasPrefix(beginning) } && beginning.contains("login page is slow"))
    }

    // MARK: Every minute

    @Test("Every minute is accounted for, and what nobody accounted for says so")
    func coverage() async throws {
        let rest = #"{"runs":[{"from":1,"to":1,"what":"small_talk","title":""},{"from":4,"to":4,"what":"other","title":"Slow login page"},{"from":3,"to":3,"what":"other","title":"Already found"}]}"#
        let result = try await MeetingAnalyst(model: Self.model(first: [Self.plan, Self.ship], rest: rest)).understand(Self.meeting, id: UUID())
        func status(at time: Double) -> CoverageSpan.Status? { result.coverage.first { $0.start <= time && time < $0.end }?.status }
        #expect(result.coverage.first?.start == 0 && result.coverage.last?.end == 25)
        #expect(status(at: 1) == .smallTalk)
        #expect(status(at: 6) == .used && status(at: 11) == .used && status(at: 16) == .used)
        #expect(status(at: 21) == .notAnalysed)
        #expect(result.alsoDiscussed == ["Slow login page"])
    }

    @Test("Talk that belongs to something found is not listed again as a subject")
    func partOfAFinding() async throws {
        let rest = #"{"runs":[{"from":4,"to":5,"what":"about_a_finding","title":"The release"}]}"#
        let result = try await MeetingAnalyst(model: Self.model(first: [Self.plan, Self.ship], rest: rest)).understand(Self.meeting, id: UUID())
        #expect(result.alsoDiscussed.isEmpty)
        #expect(result.coverage.last?.status == .used)
    }

    @Test("A chapter that could not be read is reported, and the rest still counts")
    func failedChapter() async throws {
        let long = Sample.meeting((0..<400).map { ("you", "line number \($0) says that I will send the report \($0) tomorrow") })
        let result = try await MeetingAnalyst(model: Scripted { system, user in
            if user.contains("line number 0 says") { throw MindError.badReply }
            return system.contains(Prompts.restMark) ? #"{"runs":[{"from":1,"to":999,"what":"small_talk","title":""}]}"# : "{\"items\":[]}"
        }, chapterTokens: 2_000).understand(long, id: UUID())
        #expect(result.coverage.first?.status == .notAnalysed)
        #expect((result.coverage.first?.end ?? 0) < long.duration)
    }

    /// A model that starts repeating itself never finishes. Half as much to read
    /// nearly always gets it past the place where it stuck.
    @Test("A part it chokes on is read again in halves")
    func halves() async throws {
        let sizes = Counter()
        let result = try await MeetingAnalyst(model: Scripted { system, user in
            guard !system.contains(Prompts.restMark), !system.contains(Prompts.briefMark), !system.contains(Prompts.missingMark), !system.contains(Prompts.netMark) else {
                return system.contains(Prompts.restMark) ? #"{"runs":[]}"# : system.contains(Prompts.briefMark) ? #"{"lines":[]}"# : #"{"items":[]}"#
            }
            if system.contains(Prompts.partMark) { return Sample.part }
            if system.contains(Prompts.nameMark) { return #"{"name":"The release"}"# }
            if system.contains(Prompts.judgeMark) { return #"{"verdicts":[]}"# }
            if user.contains("[12]") { sizes.add("whole"); throw MindError.badReply }
            sizes.add("half")
            return Sample.items(user.contains("line 3 ") ? [Sample.item("commitment", "Send report 3", "line 3 says I will send report 3")] : [])
        }).understand(Sample.meeting((0..<16).map { ($0 % 2 == 1 ? "you" : "speaker-1", "line \($0) says I will send report \($0)") }), id: UUID())
        #expect(sizes["whole"] == 1 && sizes["half"] == 2)
        #expect(result.insights.count == 1)
    }

    @Test("If nothing at all could be read, that is an error and not an empty meeting")
    func nothingCouldBeRead() async {
        await #expect(throws: MindError.badReply) {
            try await MeetingAnalyst(model: Scripted { _, _ in throw MindError.badReply }).understand(Self.meeting, id: UUID())
        }
    }

    @Test("Stopping half way stops")
    func cancellation() async {
        let task = Task { try await MeetingAnalyst(model: Self.model(first: [Self.plan])).understand(Self.meeting, id: UUID()) }
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
    }

    // MARK: Speed

    /// A real quarter of an hour came as 436 lines of a few words each, and half the
    /// time went on their numbers.
    @Test("Short lines by one person are read as one, and the proof still points at the very words")
    func joining() async throws {
        let lines = [("you", "I will send"), ("you", "the revised plan"), ("you", "by Thursday"), ("speaker-1", "okay"), ("speaker-1", "thank you")]
        let meeting = MeetingText(lines: lines.enumerated().map { index, line in
            EvidenceLine(id: UUID(), text: line.1, start: Double(index), end: Double(index) + 0.9, origin: .speech, speakerID: line.0)
        }, people: Sample.people, duration: 5, startedAt: Sample.meeting([]).startedAt, speech: nil)
        let seen = Counter()
        let result = try await MeetingAnalyst(model: Scripted { all, user in
            if user.contains("You: I will send the revised plan by Thursday") { seen.add("joined") }
            if user.contains(Prompts.extract) { return Sample.items([Sample.item("commitment", "Send the plan", "the revised plan by Thursday", owner: "You", due: "by Thursday")]) }
            return all.contains(Prompts.restMark) ? #"{"runs":[{"from":2,"to":2,"what":"small_talk","title":""}]}"# : #"{"items":[]}"#
        }).understand(meeting, id: UUID())
        #expect(seen["joined"] >= 1)
        let evidence = try #require(result.insights.first?.evidence.first)
        #expect(evidence.lineIDs == [meeting.lines[1].id, meeting.lines[2].id] && evidence.start == 1)
        #expect(result.coverage.map(\.status) == [.used, .smallTalk])
    }

    @Test("Different people, a pause or an unclear line are never joined away")
    func notJoining() {
        func line(_ who: String?, _ text: String, _ start: Double, unclear: Bool = false) -> EvidenceLine {
            EvidenceLine(id: UUID(), text: text, start: start, end: start + 1, origin: .speech, speakerID: who, isUnclear: unclear)
        }
        let lines = [line("a", "one", 0), line("b", "two", 1), line("b", "three", 9), line("b", "four", 10, unclear: true), line(nil, "five", 11), line(nil, "six", 12.1)]
        let joined = MeetingText(lines: lines, people: [], duration: 20, startedAt: .now, speech: nil).joiningShortLines()
        #expect(joined.text.lines.map(\.text) == ["one", "two", "three", "four", "five six"])
    }

    @Test("What is left of a part is asked about while the part is still in mind")
    func restComesWithItsPart() async throws {
        nonisolated(unsafe) var order: [String] = []
        let lock = NSLock()
        let long = Sample.meeting((0..<120).map { ("you", "line \($0) we were talking about the release and the budget again") }, gap: 8)
        _ = try await MeetingAnalyst(model: Scripted { all, user in
            lock.withLock { order.append(user.contains(Prompts.extract) ? "first" : all.contains(Prompts.restMark) ? "rest" : all.contains(Prompts.partMark) ? "about" : "more") }
            return all.contains(Prompts.partMark) ? Sample.part : all.contains(Prompts.restMark) ? #"{"runs":[]}"# : #"{"items":[]}"#
        }).understand(long, id: UUID())
        #expect(Array(order.prefix(5)) == ["first", "more", "more", "rest", "about"] && order[5] == "first")
    }

    @Test("Eight subjects at most, the longest talked about first to stay")
    func fewSubjects() async throws {
        let long = Sample.meeting((0..<24).map { ("speaker-\($0 % 2)", "we were discussing subject number \($0) for quite a while today") })
        let runs = (0..<12).map { #"{"from":\#($0 * 2 + 1),"to":\#($0 * 2 + ($0 == 11 ? 1 : 2)),"what":"other","title":"\#(["apple","river","stone","cloud","tiger","lemon","chair","piano","train","glass","horse","candle"][$0])"}"# }.joined(separator: ",")
        let result = try await MeetingAnalyst(model: Scripted { all, _ in
            all.contains(Prompts.restMark) ? "{\"runs\":[\(runs)]}" : #"{"items":[]}"#
        }, chapterTokens: 9_000).understand(long, id: UUID())
        #expect(result.alsoDiscussed.count == 8 && !result.alsoDiscussed.contains { $0.contains("candle") })
    }

    // MARK: Building the text of a meeting

    @Test("A recording becomes numbered lines with people, slides and doubts")
    func meetingText() throws {
        var session = Session(duration: 60, tracks: [], transcript: [
            TranscriptSegment(text: "hello", startMediaTime: 1, endMediaTime: 3, source: .mixed, speakerID: "you", certainty: .unclear),
            TranscriptSegment(text: "  ", startMediaTime: 3, endMediaTime: 4, source: .mixed),
            TranscriptSegment(text: "old style", startMediaTime: 5, endMediaTime: 6, source: .systemAudio)])
        session.people = [SessionPerson(id: "you", isUser: true)]
        session.screenText = [ScreenTextEntry(text: "Q3 plan", mediaTime: 2, lastSeenMediaTime: 700)]
        let text = MeetingText(session: session, deep: nil)
        #expect(text.lines.map(\.text) == ["hello", "Q3 plan", "old style"])
        #expect(text.lines[0].isUnclear && text.lines[0].speakerID == "you")
        #expect(text.lines[1].origin == .screen && text.lines[1].end - text.lines[1].start < 30)
    }
}

/// Looking again at what rested on a line somebody has put right.
@Suite("Reread")
struct RereadTests {

    @Test("Only what rested on the line changes, and what the user said about it stays")
    func reread() async throws {
        var meeting = Sample.meeting([("you", "the budget is forty thousand rupees"), ("speaker-1", "we decided to ship on Monday")])
        let first = try await MeetingAnalyst(model: AnalystTests.model(first: [
            Sample.item("keyFact", "The budget is 14,000", "the budget is forty thousand rupees"), Sample.item("decision", "Ship on Monday", "we decided to ship on Monday")]))
            .understand(meeting, id: UUID(), fingerprint: "old")
        var known = first
        known.insights[0].state = .done
        meeting.lines[0].text = "the budget is fourteen thousand rupees"
        let fresh = try await MeetingAnalyst(model: AnalystTests.model(first: [
            Sample.item("keyFact", "The budget is 14,000 rupees", "the budget is fourteen thousand rupees"), Sample.item("decision", "Ship it", "we decided to ship on Monday")]))
            .reread(meeting.lines[0].id, in: meeting, known: known, fingerprint: "new")
        #expect(Set(fresh.insights.map(\.text)) == ["The budget is 14,000 rupees", "Ship on Monday"])
        #expect(fresh.insights.first { $0.kind == .keyFact }?.state == .done && fresh.transcriptFingerprint == "new")
    }

    @Test("A finding whose words are gone is gone")
    func vanished() async throws {
        var meeting = Sample.meeting([("you", "we agreed to buy the red one"), ("speaker-1", "we decided to ship on Monday")])
        let known = try await MeetingAnalyst(model: AnalystTests.model(first: [Sample.item("decision", "Buy the red one", "we agreed to buy the red one")])).understand(meeting, id: UUID())
        meeting.lines[0].text = "we agreed to try the bread one"
        let fresh = try await MeetingAnalyst(model: AnalystTests.model(first: [])).reread(meeting.lines[0].id, in: meeting, known: known, fingerprint: "new")
        #expect(fresh.insights.isEmpty)
        #expect(fresh.brief.allSatisfy { $0.insightIDs.isEmpty })
    }
}
