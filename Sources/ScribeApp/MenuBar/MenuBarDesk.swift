import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeTranscribe
import SwiftUI

/// What stands between the recorder and the menu bar.
///
/// It looks at the engine and asks things of it, as the window does, and holds no sound. What is
/// shown is decided in `MenuBarModel`. Here are only the facts, and the few that change all the
/// time are looked up ten times a second while a recording runs, and never otherwise.
@MainActor
@Observable
final class MenuBarDesk {
    /// What was opened by hand in the place of the card.
    enum Hand: Equatable { case ask, ear }

    let engine: RecordingEngine
    let assistant: Assistant
    let asking: QuickAsk

    private(set) var model = MenuBarModel.make(.init())
    /// Whole seconds, so that the panel is drawn again only when one of them changes.
    private(set) var seconds = 0
    private(set) var left: Int?
    private(set) var endingIn: Int?
    /// Nobody has spoken for a while.
    private(set) var isQuiet = false
    /// Whether the panel is there.
    var isOpen = false { didSet { if isOpen != oldValue { opened() } } }
    var hand: Hand? { didSet { if hand != .ask { asking.clear() } } }
    /// The AI has something, and nobody has looked yet.
    private(set) var hasNews = false
    /// When a note was kept, to say so for a moment.
    private(set) var notedAt: Int?
    /// Set by the app: shows the window.
    @ObservationIgnored var showWindow: () -> Void = {}
    /// Set by the icon: takes the panel away.
    @ObservationIgnored var close: () -> Void = {}
    /// Called when the icon has to be drawn again.
    @ObservationIgnored var onChange: () -> Void = {}

    /// Called ten times a second while it records, after the wave has moved on.
    @ObservationIgnored var onMove: () -> Void = {}

    /// Not observed: the wave looks at it when it is told that it has moved.
    @ObservationIgnored private(set) var strip = SoundStrip()
    @ObservationIgnored private var you: Float = 0
    @ObservationIgnored private var others: Float = 0
    /// When the bars began to fold together, and when the tick was drawn.
    @ObservationIgnored private(set) var foldedAt: Date?
    @ObservationIgnored private(set) var tickedAt: Date?

    /// The meeting recorded last, until it was looked at or put away.
    private var fresh: UUID?
    private var freshAt = Date.distantPast
    private var soon: MenuBarModel.Soon?
    private var savedFor: TimeInterval?
    private var needsSetUp = false
    private var skipsSetUp = false
    private var hiddenMessage: String?
    /// What was ticked off a moment ago. It stays for a while, so that it can be seen and undone.
    private(set) var ticked: Set<UUID> = []
    private var justTicked: Promise?
    /// Why the last recording ended, when it was not the user who ended it.
    private(set) var whyStopped: String?
    /// The name that has written itself already.
    @ObservationIgnored var wrote: String?
    @ObservationIgnored private var was = RecordingState.idle
    @ObservationIgnored private var recording: UUID?
    @ObservationIgnored private var lastLength: TimeInterval = 0
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var minute: Timer?
    @ObservationIgnored private var isFollowing = false

    /// How long before a meeting it is spoken of.
    private static let ahead: TimeInterval = 600
    /// A result that nobody looked at makes room for what is due.
    private static let freshFor: TimeInterval = 4 * 3_600

    init(engine: RecordingEngine, assistant: Assistant) {
        self.engine = engine
        self.assistant = assistant
        asking = QuickAsk(assistant)
    }

    func start() {
        guard !isFollowing else { return }
        isFollowing = true
        lookAround()
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.lookAround() } }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        minute = timer
        follow()
    }

    // MARK: Following

    /// Reads the facts, and comes again as soon as one of them is another.
    private func follow() {
        // Only the newest look waits for changes, however often it was called in between.
        turn += 1
        #if DEBUG
        looks += 1
        #endif
        let mine = turn
        let facts = withObservationTracking { gather() } onChange: { [weak self] in Task { @MainActor in if self?.turn == mine { self?.follow() } } }
        notice(facts.state)
        listen(to: isFirst ? nil : engine.statusMessage)
        if isFirst { lastMessage = engine.statusMessage; isFirst = false }
        let new = MenuBarModel.make(facts)
        if new != model {
            // What needs somebody now does not wait behind a question.
            if new.card?.isUrgent == true, new.card != model.card { hand = nil }
            model = new
        }
        let news = facts.fresh.map { $0.brief != nil && $0.work == nil } == true && seen != facts.fresh?.id
        if hasNews != news { hasNews = news }
        if isOpen, news { look() }
        onChange()
    }
    private var seen: UUID?

    /// What the recorder has to say, for as long as it is news. Marks can be seen, and are not
    /// said as well.
    private(set) var note: String?
    @ObservationIgnored private var lastMessage: String?
    private func listen(to message: String?) {
        guard message != lastMessage else { return }
        lastMessage = message
        let new = message.flatMap { $0.hasPrefix("Marked") ? nil : $0 }
        if note != new { note = new }
        guard new != nil else { return }
        Task { try? await Task.sleep(for: .seconds(7)); if note == new { note = nil } }
    }
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var isFirst = true

    private func gather() -> MenuBarModel.Facts {
        var facts = MenuBarModel.Facts()
        facts.state = engine.state
        _ = engine.statusMessage
        facts.isMuted = engine.isMicrophoneMuted
        facts.hasMicrophone = engine.settings.micEnabled
        facts.hasOthers = engine.settings.systemAudioEnabled
        facts.isReadingScreen = engine.isReadingScreen
        facts.microphoneNote = engine.isMicrophoneMuted ? nil : engine.microphoneSuspensionNote
        facts.ending = engine.meetingEndOffer?.appName
        facts.justSaved = savedFor
        facts.call = engine.meetingOffer.map { .init(app: $0.appName, title: $0.title, startsIn: $0.startsIn) }
        facts.needsSetUp = needsSetUp && !skipsSetUp
        facts.soon = soon
        facts.ear = switch engine.alwaysListening.mode {
        case .off: .off
        case .listening: .waiting
        case .capturing, .saving: .keeping
        case .paused: .paused
        case .yielding: .standingBy
        case .blocked(let why): .blocked(why)
        }
        if let message = engine.lastError, message != hiddenMessage { facts.troubles.append(.message(message)) }
        if let notice = engine.trackNotice { facts.troubles.append(.sound(notice)) }
        if engine.settings.micEnabled, engine.permissions.microphone == .denied { facts.troubles.append(.noMicrophone) }
        if engine.diskGuard.level != .ok {
            let sources = 1 + (engine.settings.micEnabled ? 1 : 0) + (engine.settings.systemAudioEnabled ? 1 : 0)
            facts.troubles.append(.disk(free: engine.diskGuard.formattedAvailable, hours: engine.diskGuard.estimatedHoursRemaining(bitRatePerSource: engine.settings.bitRatePerSource, sources: sources), isCritical: engine.diskGuard.level == .critical))
        }
        if !engine.state.isActive {
            facts.fresh = freshMeeting()
            let today = TodayModel.make(promises: assistant.promises, hasInsights: !assistant.insights.isEmpty, unread: 0)
            facts.due = (justTicked.map { [$0] } ?? []) + (today.overdue + today.dueToday).filter { $0.id != justTicked?.id }
        }
        return facts
    }

    private func freshMeeting() -> MenuBarModel.Fresh? {
        guard let fresh, let session = assistant.session(fresh) else { return nil }
        let found = assistant.insights[fresh]
        var work: MenuBarModel.Work?
        if engine.isFinalisingTranscript, engine.finalisingSessionID == fresh { work = .writing(engine.finalisingDescription) } else if case .running(fresh, _, let fraction)? = engine.deepTranscripts?.status { work = .writing("Listening again, carefully: \(Int(fraction * 100))%") } else {
            switch assistant.stage(of: fresh) {
            case .reading(let fraction, let label)?: work = .reading(fraction: fraction, label: label)
            case .waiting?: work = .waiting
            case .failed(let why)?: work = .failed(why)
            default: break
            }
        }
        let isMine: (Insight) -> Bool = { insight in insight.ownerID == SessionPerson.userID || session.people?.first { $0.id == insight.ownerID }?.isUser == true }
        return .init(id: fresh, title: session.title, duration: session.duration, work: found == nil ? work : nil, brief: found.map { $0.brief.first?.text ?? "Nothing was decided or promised." },
                     promises: Array((found?.insights ?? []).filter { $0.kind == .commitment && $0.verdict != .trivial && isMine($0) }.prefix(2)))
    }

    /// What begins and what ends.
    private func notice(_ state: RecordingState) {
        defer { was = state }
        if state.isActive, !was.isActive {
            strip = SoundStrip()
            recording = engine.currentSession?.id
            foldedAt = nil; tickedAt = nil
            savedFor = nil
            fresh = nil
            hand = nil
            seconds = 0
        }
        if state.isActive { recording = engine.currentSession?.id ?? recording }
        // What was said about a recording is no news when it is over.
        if was.isActive, !state.isActive, note != nil { note = nil }
        if state == .stopping, was.isActive { lastLength = engine.mediaElapsed; foldedAt = Date() }
        if state == .idle, was != .idle, let recording {
            self.recording = nil
            if foldedAt == nil { foldedAt = Date() }
            let isByItself = engine.alwaysListening.mode.isArmed && engine.alwaysListening.mode != .yielding
            whyStopped = engine.statusMessage.flatMap { $0.hasPrefix("Stopped") ? $0 : nil }
            // Too short to keep, or a conversation that was kept by itself, which would come all day.
            if !isByItself, lastLength >= 1 { saved(recording) } else { foldedAt = nil }
        }
        tick(while: state.isActive)
    }

    private func saved(_ id: UUID) {
        tickedAt = max(Date(), (foldedAt ?? Date()).addingTimeInterval(0.6))
        savedFor = lastLength
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !engine.state.isActive else { return }
            savedFor = nil
            foldedAt = nil; tickedAt = nil
            fresh = id
            freshAt = Date()
        }
    }

    private func tick(while isLive: Bool) {
        guard isLive != (ticker != nil) else { return }
        ticker?.invalidate()
        ticker = nil
        guard isLive else { return }
        let timer = Timer(timeInterval: SoundStrip.step, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        tick()
    }

    private func tick() {
        if engine.state == .recording {
            // Ordinary speech is between a hundredth and a tenth.
            let now = engine.currentRMS
            you = max(now.you * 4.5, you * 0.4)
            others = max(now.others * 4.5, others * 0.4)
            strip.add(you: you, others: others, isMuted: engine.isMicrophoneMuted || !engine.settings.micEnabled)
            onMove()
        }
        func set<T: Equatable>(_ path: ReferenceWritableKeyPath<MenuBarDesk, T>, _ value: T) { if self[keyPath: path] != value { self[keyPath: path] = value } }
        set(\.seconds, Int(engine.mediaElapsed))
        set(\.left, engine.remaining.map { Int($0.rounded(.up)) })
        set(\.endingIn, engine.meetingEndCountdownRemaining.map { max(0, Int($0.rounded())) })
        set(\.isQuiet, engine.state == .recording && strip.quiet > 10)
        onChange()
    }

    /// What no change announces: the calendar, and the time.
    private func lookAround() {
        let needs = !WhisperEngine.isAvailable
        if needs != needsSetUp { needsSetUp = needs }
        var next: MenuBarModel.Soon?
        if engine.settings.calendarNaming, !engine.state.isActive, let event = engine.calendarTitles.next(within: Self.ahead, from: Date()) {
            next = .init(title: event.title, people: event.people, start: event.start, before: assistant.before(event.title, event.people))
        }
        if next != soon { soon = next }
        if fresh != nil, Date().timeIntervalSince(freshAt) > Self.freshFor { fresh = nil }
        // The minutes until it begins are words, and words are made when something changes.
        if soon != nil { follow() }
    }

    private func opened() {
        if isOpen { lookAround(); engine.permissions.refreshMicrophone(); look() } else { hand = nil; notedAt = nil }
    }

    private func look() { if let fresh, assistant.insights[fresh] != nil { seen = fresh; if hasNews { hasNews = false } } }

    /// Words for a picture, where nobody speaks.
    private(set) var invented: String?
    #if DEBUG
    func say(_ words: String) { invented = words }
    /// How often the facts were looked at.
    @ObservationIgnored private(set) var looks = 0
    func set(_ model: MenuBarModel, seconds: Int, endingIn: Int?) {
        self.model = model
        self.seconds = seconds
        self.endingIn = endingIn
        if model.face == .saved { foldedAt = Date(); tickedAt = Date() }
    }
    func invent(you: Float, others: Float, isMuted: Bool, isMarked: Bool) { strip.add(you: you, others: others, isMuted: isMuted); if isMarked { strip.mark() } }
    #endif

    // MARK: Hands

    func main() { engine.state.isActive ? engine.stop() : record() }

    func record() {
        guard engine.state == .idle else { return }
        if engine.meetingOffer != nil { engine.acceptMeetingOffer() } else { engine.start() }
    }

    func pause() { engine.state == .paused ? engine.resume() : engine.pause() }

    func mute() { if engine.state.isActive, engine.settings.micEnabled { engine.toggleMicrophoneMute() } }

    func mark() { if engine.state.isActive, engine.markCurrentMoment(source: .mac) { strip.mark() } }

    /// One line, in the file of the meeting's own notes, where the window finds it too.
    func jot(_ text: String) -> Bool {
        guard let id = engine.currentSession?.id, NoteBook.append(text, at: engine.mediaElapsed, in: engine.store.directory(for: id)) else { return false }
        notedAt = Int(engine.mediaElapsed)
        Task { let at = notedAt; try? await Task.sleep(for: .seconds(2.5)); if notedAt == at { notedAt = nil } }
        return true
    }

    func tick(_ id: UUID) {
        if ticked.contains(id) {
            ticked.remove(id)
            if let promise = justTicked { assistant.setDone(false, promise) }
            justTicked = nil
        } else if let promise = assistant.promises.first(where: { promise in promise.id == id || promise.proofs.contains { $0.insightID == id } }) {
            ticked = [id]
            justTicked = promise
            assistant.setDone(true, promise)
            Task {
                try? await Task.sleep(for: .seconds(3))
                if ticked.contains(id) { justTicked = nil; ticked = []; lookAround() }
            }
        }
    }

    func hearAgain() { engine.dismissTrackNotice(); engine.rebuildSystemAudio() }

    func putAway() {
        switch model.card {
        case .fresh: fresh = nil
        case .setUp: skipsSetUp = true
        case .trouble(.message(let message)): hiddenMessage = message; engine.dismissLastError()
        case .trouble(.sound): engine.dismissTrackNotice()
        default: break
        }
    }

    func setAutoStop(_ minutes: Int) { engine.setAutoStop(minutes == 0 ? nil : TimeInterval(minutes) * 60) }

    func open(_ id: UUID) { if id == fresh { fresh = nil }; engine.revealSession(id); window() }

    func open(pane: String) { engine.settings.selectedPane = pane; window() }

    private func window() { close(); showWindow(); NSApp.activate() }
}
