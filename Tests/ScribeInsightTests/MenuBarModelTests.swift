import Foundation
import ScribeCore
@testable import ScribeInsight
import Testing

@Suite("What the menu bar shows")
struct MenuBarModelTests {
    typealias Model = MenuBarModel
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func make(_ change: (inout Model.Facts) -> Void) -> Model {
        var facts = Model.Facts()
        change(&facts)
        return Model.make(facts, now: Self.now)
    }

    static let promise = TodayModelTests.promise("Send the refund list", dueIn: 0)
    static let fresh = Model.Fresh(id: UUID(), title: "Lahore refund processing", duration: 2_520, brief: "Refunds go out on Friday.")
    static let before = BeforeMeeting(title: "Design review", yours: [.init(id: UUID(), text: "Send the list", owner: "You", when: "today", meeting: "Design review", sessionID: UUID())], theirs: [], lastTime: nil)
    static let soon = Model.Soon(title: "Design review", people: ["Ayesha Khan", "Ravi Shah"], start: now.addingTimeInterval(330), before: before)
    static let call = Model.Call(app: "Teams", title: "Design review")
    static let disk = Model.Trouble.disk(free: "2 GB", hours: 9, isCritical: true), filling = Model.Trouble.disk(free: "20 GB", hours: 90, isCritical: false)

    // MARK: At rest

    @Test("With nothing to say there is no card")
    func rest() {
        let model = make { _ in }
        #expect(model == Model(line: "Ready", title: "Record a meeting", button: "Record", card: nil, face: .rest, spoken: "Scribe. Ready", isLive: false))
    }

    @Test("Something due can be ticked off here, and the rest is counted")
    func due() {
        #expect(make { $0.due = [Self.promise] }.card == .due(Self.promise, more: 0))
        #expect(make { $0.due = [Self.promise, Self.promise, Self.promise] }.card == .due(Self.promise, more: 2))
    }

    @Test("A meeting that is near gives its name to the button")
    func near() {
        let model = make { $0.soon = Self.soon; $0.due = [Self.promise] }
        #expect(model.line == "In 6 minutes, with Ayesha and Ravi")
        #expect(model.title == "Design review")
        #expect(model.button == "Record Design review")
        #expect(model.face == .soon)
        #expect(model.card == .soon(Self.soon))
        #expect(model.card?.isUnderstood == true)
    }

    @Test("A name that is too long stays out of the button, and a meeting with nobody known has no card")
    func longName() {
        let model = make { $0.soon = .init(title: "Quarterly planning for the whole of the north", start: Self.now.addingTimeInterval(59)); $0.due = [Self.promise] }
        #expect(model.button == "Record")
        #expect(model.line == "In 1 minute")
        #expect(model.card == .due(Self.promise, more: 0))
    }

    @Test("Names of people", arguments: [([], ""), (["Ayesha Khan"], "Ayesha"), (["A B", "C D", "E F"], "A, C and 1 more"), (["ravi@example.com"], "ravi")])
    func people(names: [String], said: String) { #expect(Model.names(names) == said) }

    // MARK: A call

    @Test("A call that was noticed comes before everything that can wait")
    func noticed() {
        let model = make { $0.call = Self.call; $0.fresh = Self.fresh; $0.soon = Self.soon; $0.due = [Self.promise]; $0.needsSetUp = true }
        #expect(model.card == .call(Self.call))
        #expect(model.face == .call)
        #expect(model.line == "A call has started")
        #expect(model.button == "Record Design review")
        #expect(make { $0.call = .init(app: "Teams") }.title == "A call in Teams")
    }

    @Test("Before it records by itself it counts", arguments: [(1, "Recording in 1 second"), (5, "Recording in 5 seconds")])
    func counting(seconds: Int, said: String) {
        let model = make { $0.call = .init(app: "Teams", title: "Design review", startsIn: seconds) }
        #expect(model.line == said)
        #expect(model.button == "Record Now")
    }

    // MARK: Recording

    @Test("While people talk, nothing that can wait is shown")
    func calm() {
        let model = make { $0.state = .recording; $0.fresh = Self.fresh; $0.soon = Self.soon; $0.due = [Self.promise]; $0.call = Self.call; $0.needsSetUp = true; $0.troubles = [Self.filling] }
        #expect(model.card == nil)
        #expect(model.face == .recording)
        #expect(model.line == "Recording")
        #expect(model.button == "Stop")
        #expect(model.isLive)
    }

    @Test("Each way of recording says what it is")
    func ways() {
        func check(_ line: String, _ face: Model.Face, _ change: (inout Model.Facts) -> Void) {
            let model = make { $0.state = .recording; change(&$0) }
            #expect(model.line == line)
            #expect(model.face == face)
            #expect(model.button == "Stop")
        }
        check("Recording, without your voice", .muted) { $0.isMuted = true }
        check("Paused", .paused) { $0.state = .paused; $0.isMuted = true }
        check("Recording the others", .recording) { $0.hasMicrophone = false }
        check("Recording, and reading the screen", .recording) { $0.isReadingScreen = true }
        check("Recording. Your microphone: reconnecting…", .recording) { $0.microphoneNote = "Reconnecting…" }
        check("Recording only you", .deaf) { $0.troubles = [.sound(.cannotHearOthers)] }
        check("Recording only the others", .deaf) { $0.troubles = [.sound(.cannotHearYou)] }
        check("Still recording", .ending) { $0.ending = "Teams"; $0.isMuted = true }
        check("Keeping this conversation", .earKeeping) { $0.ear = .keeping }
    }

    @Test("A call that has ended comes before a side that is silent, because a lost ending cannot be made again")
    func ending() {
        let model = make { $0.state = .recording; $0.ending = "Teams"; $0.troubles = [.sound(.cannotHearOthers), Self.disk] }
        #expect(model.card == .ending(app: "Teams"))
        #expect(make { $0.state = .recording; $0.troubles = [Self.disk, .sound(.cannotHearOthers)] }.card == .trouble(.sound(.cannotHearOthers)))
        #expect(make { $0.state = .recording; $0.troubles = [Self.disk] }.card == .trouble(Self.disk))
    }

    // MARK: Afterwards

    @Test("Saving, saved, and then what came of it")
    func after() {
        #expect(make { $0.state = .stopping }.face == .saving)
        #expect(!make { $0.state = .stopping }.isLive)
        let saved = make { $0.justSaved = 2_520; $0.fresh = Self.fresh }
        #expect(saved.face == .saved && saved.title == "42 minutes" && saved.card == nil)
        let model = make { $0.fresh = Self.fresh; $0.soon = Self.soon; $0.due = [Self.promise] }
        #expect(model.card == .fresh(Self.fresh))
    }

    @Test("The light is only around what the AI wrote, and moves only while it reads")
    func light() {
        func card(_ work: Model.Work?, brief: String? = nil) -> Model.Card { .fresh(.init(id: UUID(), title: "", duration: 60, work: work, brief: brief)) }
        #expect(card(.reading(fraction: 0.5, label: "")).isUnderstood && card(.reading(fraction: 0.5, label: "")).isWorking)
        #expect(card(nil, brief: "Said").isUnderstood && !card(nil, brief: "Said").isWorking)
        for work in [Model.Work.writing(nil), .waiting, .failed("")] { #expect(!card(work).isUnderstood && !card(work).isWorking) }
        #expect(!card(nil).isUnderstood)
        #expect(!Model.Card.due(Self.promise, more: 0).isUnderstood && !Model.Card.call(Self.call).isUnderstood && !Model.Card.trouble(Self.disk).isUnderstood)
    }

    // MARK: Trouble

    @Test("What is wrong comes first, except a disk that has weeks")
    func trouble() {
        #expect(make { $0.troubles = [Self.disk]; $0.call = Self.call }.card == .trouble(Self.disk))
        #expect(make { $0.troubles = [Self.disk] }.face == .trouble)
        #expect(make { $0.troubles = [.noMicrophone] }.face == .trouble)
        #expect(make { $0.troubles = [Self.filling]; $0.due = [Self.promise] }.card == .due(Self.promise, more: 0))
        #expect(make { $0.troubles = [Self.filling] }.card == .trouble(Self.filling))
        #expect(make { $0.troubles = [Self.filling] }.face == .rest)
        // One side was silent in a recording that is over.
        #expect(make { $0.troubles = [.sound(.cannotHearOthers)] }.card == nil)
    }

    @Test("New here: what is left to do comes before what was found")
    func setUp() {
        #expect(make { $0.needsSetUp = true; $0.fresh = Self.fresh; $0.due = [Self.promise] }.card == .setUp)
    }

    // MARK: Always Listening

    @Test("The ear is there for as long as the microphone is open", arguments: [
        (Model.Ear.waiting, Model.Face.ear, "Waiting for a voice"), (.paused, .earPaused, "Paused"), (.blocked("No access"), .trouble, "It cannot listen"), (.standingBy, .rest, "Record a meeting"), (.off, .rest, "Record a meeting"),
    ])
    func ear(ear: Model.Ear, face: Model.Face, title: String) {
        let model = make { $0.ear = ear; $0.due = [Self.promise] }
        #expect(model.face == face)
        #expect(model.title == title)
        #expect(model.card == .due(Self.promise, more: 0))
    }

    @Test("A meeting that is near does not hide the ear")
    func earAndMeeting() { #expect(make { $0.ear = .waiting; $0.soon = Self.soon }.face == .ear) }

    @Test("Standing by, it is the recording that is shown")
    func standingBy() { #expect(make { $0.ear = .standingBy; $0.state = .recording }.face == .recording) }

    // MARK: Words

    @Test("How long it was", arguments: [(0, "0 seconds"), (1, "1 second"), (59, "59 seconds"), (60, "1 minute"), (2_520, "42 minutes"), (3_600, "1 hour"), (3_900, "1 hour 5 minutes"), (7_260, "2 hours 1 minute")])
    func length(seconds: Int, said: String) { #expect(Model.length(TimeInterval(seconds)) == said) }

    @Test("Somebody who does not see the icon hears what it says")
    func spoken() {
        #expect(make { $0.state = .recording; $0.isMuted = true }.spoken == "Scribe. Recording, without your voice")
        #expect(make { $0.soon = Self.soon }.spoken == "Scribe. In 6 minutes, with Ayesha and Ravi. Design review")
    }
}
