import Foundation
import Testing
import ScribeCore
@testable import ScribeInsight

/// What Scribe may do by itself.
@Suite("ActionPolicy")
struct ActionPolicyTests {

    @Test("It starts careful")
    func defaults() {
        let policy = ActionPolicy()
        #expect(ActionKind.allCases.map(policy.allowed) == [.automatic, .suggest, .askFirst, .askFirst, .suggest, .askFirst])
    }

    @Test("Nothing can be raised above its ceiling, by hand or by a settings file")
    func ceilings() throws {
        var policy = ActionPolicy()
        for kind in ActionKind.allCases { policy.set(kind, .automatic) }
        #expect(ActionKind.allCases.map(policy.allowed) == [.automatic, .automatic, .askFirst, .askFirst, .suggest, .askFirst])
        let file = Data(#"{"freedoms":{"sendToAI":"automatic","draftMessage":"automatic","addReminder":"off","deleteEverything":"automatic"}}"#.utf8)
        let loaded = try JSONDecoder().decode(ActionPolicy.self, from: file)
        #expect(loaded.allowed(.sendToAI) == .askFirst && loaded.allowed(.draftMessage) == .suggest && loaded.allowed(.addReminder) == .off)
        #expect(loaded.allowed(.analyse) == .automatic)
    }

    /// There is nothing to switch on, because there is nothing that does it.
    @Test("Sending and deleting are not things it can be allowed to do")
    func noSuchKinds() {
        #expect(!ActionKind.allCases.contains { ["delete", "send", "sendMessage"].contains($0.rawValue) })
    }
}

@Suite("Receipts")
struct ReceiptTests {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("receipts-\(UUID().uuidString).json")

    @Test("A receipt is written before the thing is done, so a crash cannot look like success")
    func beforeAndAfter() throws {
        let store = ReceiptStore(url: url)
        let id = try store.begin(.addReminder, summary: "Reminder for Thursday", insightID: UUID(), heardAt: 872)
        #expect(ReceiptStore(url: url).all.first?.outcome == .unfinished)
        try store.finish(id, .done, undo: .deleteReminder("abc", title: "Send the plan"))
        #expect(ReceiptStore(url: url).all.first?.outcome == .done)
        #expect(store.all.first?.canUndo == true)
        try store.markUndone(id)
        #expect(store.all.first?.outcome == .undone && store.all.first?.canUndo == false)
    }

    @Test("It says why, by the moment, and never by the words")
    func why() throws {
        let store = ReceiptStore(url: url)
        try store.begin(.addReminder, summary: "Reminder added", insightID: UUID(), heardAt: 872)
        #expect(store.all[0].reason == "Because of what you said at 14:32")
    }

    @Test("When a meeting is deleted, what was done because of it is forgotten, and nothing else")
    func forgotten() throws {
        let store = ReceiptStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("receipts-\(UUID().uuidString).json")), gone = UUID(), kept = UUID()
        try store.begin(.addReminder, summary: "Added “Call the bank”", insightID: gone, heardAt: 1)
        try store.begin(.addReminder, summary: "Added “Send the plan”", insightID: kept, heardAt: 2)
        try store.forget([gone])
        #expect(store.all.map(\.insightID) == [kept])
    }

    @Test("Newest first, and the list does not grow for ever")
    func bounded() throws {
        let store = ReceiptStore(url: url)
        for index in 0..<520 { try store.begin(.analyse, summary: "\(index)", insightID: nil, heardAt: nil) }
        #expect(store.all.count == 500 && store.all.first?.summary == "519")
    }
}

@Suite("ActionProposer")
struct ActionProposerTests {
    static let day = Date(timeIntervalSince1970: 1_798_621_200)

    static func promise(_ text: String, mine: Bool = true, due: Date? = day, phrase: String? = "Friday", certainty: Certainty = .likely,
                        state: InsightState = .open, author: InsightAuthor = .local) -> Insight {
        Insight(kind: .commitment, text: text, ownerID: mine ? "you" : "speaker-1", duePhrase: phrase, dueDate: due,
                evidence: [Evidence(lineIDs: [UUID()], quote: "q", start: 1, end: 2, origin: .speech)], state: state, author: author, certainty: certainty)
    }

    static func meeting(_ insights: [Insight]) -> MeetingInsights {
        MeetingInsights(sessionID: UUID(), transcriptFingerprint: "", modelID: "", brief: [], insights: insights, coverage: [])
    }

    @Test("Only what you promised, and only when it is clear")
    func onlyYours() {
        let mine = Self.promise("Send the plan")
        let ready = ActionProposer.make(Self.meeting([mine, Self.promise("Theirs", mine: false), Self.promise("Mumbled", certainty: .unclear),
                                                      Self.promise("Done", state: .done), Self.promise("No", state: .dismissed(.wrong))]),
                                        people: [SessionPerson(id: "you", isUser: true)], answered: [], policy: ActionPolicy())
        #expect(ready.map(\.insightID) == [mine.id] && ready[0].title == "Send the plan" && ready[0].due == Self.day)
    }

    @Test("No day, no guess: it asks, with the words that were said")
    func asksWhen() {
        let ready = ActionProposer.make(Self.meeting([Self.promise("Send it", due: nil, phrase: "kal tak")]), people: [], answered: [], policy: ActionPolicy())
        #expect(ready[0].due == nil && ready[0].question == "When? You said \u{2068}“kal tak”\u{2069}.")
        #expect(ActionProposer.make(Self.meeting([Self.promise("Send it", due: nil, phrase: nil)]), people: [], answered: [], policy: ActionPolicy())[0].question == "When? No day was said.")
    }

    @Test("Never twice, never more than five, and never when switched off")
    func limits() {
        let many = (0..<9).map { Self.promise("Promise \($0)") }
        #expect(ActionProposer.make(Self.meeting(many), people: [], answered: [], policy: ActionPolicy()).count == 5)
        #expect(!ActionProposer.make(Self.meeting(many), people: [], answered: [many[0].id], policy: ActionPolicy()).contains { $0.insightID == many[0].id })
        var off = ActionPolicy()
        off.set(.addReminder, .off)
        #expect(ActionProposer.make(Self.meeting(many), people: [], answered: [], policy: off).isEmpty)
    }

    @Test("The follow-up lists what was agreed, by whom, and nothing in doubt")
    func followUp() {
        let text = FollowUp.draft(title: "Release", date: Self.day, insights: Self.meeting([
            Self.promise("Send the plan"), Self.promise("Check the budget", mine: false, due: nil, phrase: nil), Self.promise("Mumbled", certainty: .unclear),
            Insight(kind: .decision, text: "Ship on Monday", evidence: []), Insight(kind: .openQuestion, text: "Who pays?", evidence: [])]),
            people: [SessionPerson(id: "you", isUser: true), SessionPerson(id: "speaker-1", name: "Rishi")], yourName: "Basel")
        #expect(text.contains("- Ship on Monday") && text.contains("- Basel: Send the plan") && text.contains("- Rishi: Check the budget") && text.contains("- Who pays?"))
        #expect(!text.contains("Mumbled"))
    }
}

/// When it may speak up.
@Suite("BriefTiming")
struct BriefTimingTests {
    static let now = Date(timeIntervalSince1970: 1_798_621_200)

    @Test("Never during a recording, and not lost because of one")
    func recording() {
        var timing = BriefTiming()
        #expect(timing.decide(.meetingRead, at: Self.now, isRecording: true) == .later)
        #expect(timing.decide(.meetingRead, at: Self.now, isRecording: false) == .now)
    }

    @Test("Four a day at most")
    func fourADay() {
        var timing = BriefTiming()
        for _ in 0..<4 { #expect(timing.decide(.meetingRead, at: Self.now, isRecording: false) == .now); timing.opened(.meetingRead) }
        #expect(timing.decide(.meetingRead, at: Self.now, isRecording: false) == .never)
        #expect(timing.decide(.meetingRead, at: Self.now.addingTimeInterval(86_400), isRecording: false) == .now)
    }

    @Test("Three ignored in a row and it stops, and says that it did")
    func ignored() {
        var timing = BriefTiming()
        for day in 0..<3 { _ = timing.decide(.morning, at: Self.now.addingTimeInterval(Double(day) * 86_400), isRecording: false) }
        #expect(timing.decide(.morning, at: Self.now.addingTimeInterval(4 * 86_400), isRecording: false) == .never)
        #expect(timing.quieted == [.morning])
        #expect(timing.decide(.meetingRead, at: Self.now.addingTimeInterval(4 * 86_400), isRecording: false) == .now)
        timing.wake(.morning)
        #expect(timing.decide(.morning, at: Self.now.addingTimeInterval(5 * 86_400), isRecording: false) == .now)
    }

    @Test("One morning note a day")
    func oneMorning() {
        var timing = BriefTiming()
        #expect(timing.decide(.morning, at: Self.now, isRecording: false) == .now)
        #expect(timing.decide(.morning, at: Self.now.addingTimeInterval(3_600), isRecording: false) == .never)
    }

    /// The Mac may be on a shared screen.
    @Test("What it says is a count and never the content")
    func discreet() {
        #expect(BriefTiming.words(.meetingRead, count: 3) == "Your meeting is ready. 3 things to look at.")
        #expect(BriefTiming.words(.meetingRead, count: 1) == "Your meeting is ready. 1 thing to look at.")
        #expect(BriefTiming.words(.morning, count: 2) == "2 things are due today.")
        #expect(BriefTiming.words(.beforeMeeting, count: 1) == "Before your next meeting: 1 open promise.")
    }
}
