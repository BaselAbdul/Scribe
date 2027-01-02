import AppKit
import Observation
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeTranscribe
import ScribeUI
import SwiftUI

/// Everything Scribe understands, for the whole app.
///
/// The recorder knows nothing about this and works the same without it. It is told
/// when a meeting is ready and does the rest: has it read, keeps what was found,
/// follows promises, and remembers what the user said about any of it.
@MainActor
@Observable
final class Assistant {

    let engine: RecordingEngine
    let thinking: ThinkingQueue
    let player = ProofPlayer()

    @ObservationIgnored let meaning = MeaningIndex(model: OllamaMeaning())
    private(set) var insights: [UUID: MeetingInsights] = [:]
    private(set) var promises: [Promise] = []
    private(set) var hasLoaded = false
    private(set) var health: Health?
    var memory: AssistantMemory { didSet { if memory != oldValue { memory.save(to: Self.memoryURL(folder)) } } }
    private(set) var voices: VoiceBook
    /// The last thing that was taken off a list, so that it can be put back.
    private(set) var undo: (label: String, action: () -> Void)?

    /// What a line means in English, for the meetings somebody asked to read so.
    private(set) var english: [UUID: [UUID: String]] = [:]
    private(set) var translating: [UUID: Double] = [:]
    /// The calendar meeting that was last mentioned, so that it is mentioned once.
    @ObservationIgnored var spokenOf: String?
    /// Goes up when something changes on disk that is not observed by itself.
    var activityVersion = 0

    @ObservationIgnored private(set) lazy var phoneDesk = PhoneDesk(engine: engine, assistant: self, folder: folder)
    @ObservationIgnored let receipts: ReceiptStore
    @ObservationIgnored let reminders = RemindersWriter()
    @ObservationIgnored let shelf: SharedShelf
    @ObservationIgnored private let model: any ThinkingModel
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Whatever the model is doing outside the reading queue, by name, so that it can be
    /// stopped when a recording starts.
    @ObservationIgnored private var work: [String: Task<Void, Never>] = [:]
    /// Lines that were put right and not looked at again yet, in order.
    @ObservationIgnored private var corrected: [UUID: [UUID]] = [:]
    @ObservationIgnored private var isBusy = false
    @ObservationIgnored var addingReminders: Set<UUID> = []
    /// English for quotes in what Claude or ChatGPT suggested, which is not kept until it is
    /// accepted.
    private(set) var quotesInEnglish: [String: String] = [:]

    static var standardFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Scribe", isDirectory: true)
    }
    private static func memoryURL(_ folder: URL) -> URL { folder.appendingPathComponent("assistant.json") }

    init(engine: RecordingEngine, model: any ThinkingModel = OllamaClient(), folder: URL = Assistant.standardFolder) {
        self.engine = engine
        self.model = model
        self.folder = folder
        receipts = ReceiptStore(url: folder.appendingPathComponent("receipts.json"))
        shelf = SharedShelf(folder: folder.appendingPathComponent("Shelf", isDirectory: true))
        memory = AssistantMemory.load(from: Self.memoryURL(folder))
        voices = VoiceBook.load(from: folder.appendingPathComponent("voices.json"))
        thinking = ThinkingQueue(store: engine.store, model: model)

        thinking.onFinished = { [weak self] in self?.adopt($0) }
        thinking.taste = { [weak self] in self?.taste ?? Taste() }
        engine.onMeetingReady = { [weak self] in self?.meetingIsReady($0) }
        engine.onBusy = { [weak self] isBusy in
            guard let self else { return }
            self.isBusy = isBusy
            if isBusy {
                self.player.stop()
                for task in self.work.values { task.cancel() }
                self.work = [:]
                self.thinking.hold(.recording)
            } else {
                self.thinking.release(.recording)
                for id in self.corrected.keys { self.lookAgain(id) }
                self.putIntoEnglish()
                self.prepareMeaning()
            }
        }
        engine.deepTranscripts?.onWorking = { [weak self] isWorking in
            if isWorking { self?.thinking.hold(.improving) } else { self?.thinking.release(.improving) }
        }
        engine.isReading = { [weak self] in self?.thinking.isReading == true }
        engine.isCharging = PowerSource.isCharging
        engine.deepTranscripts?.moment = { !PowerSource.isPlenty() ? .needsPower : MemoryRoom.isEnough(for: 3_500_000_000) ? .good : .needsRoom }
        engine.deepTranscripts?.wantsVoices = { [weak self] in self?.memory.remembersVoices == true }
        engine.deepTranscripts?.onVoices = { [weak self] id, voices in
            guard let self, self.memory.remembersVoices else { return }
            self.voices.heard(voices, in: id)
            self.voices.save(to: self.voicesURL)
        }
        engine.onDeleted = { [weak self] in self?.forget($0) }
        engine.onLibraryMoved = { [weak self] store in
            self?.thinking.adopt(store)
            self?.phoneDesk.stop()
            self?.phoneDesk.start()
            self?.insights = [:]
            self?.hasLoaded = false
            self?.undo = nil
        }
        // At launch the window is there before the recordings are. Loading before they had
        // been read found nothing, and nothing asked again.
        engine.onRead = { [weak self] in self?.load() }
        engine.onChanged = { [weak self] session in
            guard let self, self.shelf.isShared(session.id) else { return }
            try? self.shelf.refresh(session, insights: self.insights[session.id])
        }
    }

    // MARK: Loading

    /// Reads what is already known, away from the main thread. A library in iCloud
    /// can take its time.
    func load() {
        loading?.cancel()
        let ids = engine.sessions.map(\.id).filter { insights[$0] == nil }, store = InsightStore(store: engine.store)
        loading = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { store.loadAll(ids) }.value
            guard let self, !Task.isCancelled else { return }
            // In one go, or every page is drawn again for each of them.
            if !found.isEmpty { self.insights.merge(found.map { ($0.sessionID, $0) }) { $1 } }
            if self.hasLoaded != self.engine.hasReadSessionsFolder { self.hasLoaded = self.engine.hasReadSessionsFolder }
            self.rebuild()
            self.putIntoEnglish()
        }
    }

    func checkHealth() async { health = await model.health() }

    /// How much of the reading model is there, while it is being downloaded.
    private(set) var readerProgress: Double?
    private(set) var readerProblem: String?
    @ObservationIgnored private var readerDownload: Task<Void, Never>?

    func downloadReader() {
        guard readerDownload == nil else { return }
        readerProblem = nil
        readerProgress = 0
        readerDownload = Task { [weak self] in
            do {
                try await OllamaClient().pull { now in Task { @MainActor in if self?.readerDownload != nil { self?.readerProgress = now } } }
            } catch is CancellationError {} catch {
                self?.readerProblem = "The download stopped. Check that Ollama is open, that there is internet, and that 8 GB are free. It goes on where it stopped."
            }
            self?.readerDownload = nil
            self?.readerProgress = nil
            await self?.checkHealth()
            self?.thinking.poke()
        }
    }

    func cancelReader() { readerDownload?.cancel() }

    /// Every meeting that was read, with what was found in it.
    var readMeetings: [LedgerMeeting] {
        engine.sessions.filter { $0.isSample != true }.compactMap { session in
            insights[session.id].map { LedgerMeeting(id: session.id, title: session.title, date: session.createdAt, people: session.people ?? [], insights: $0) }
        }
    }

    /// The meeting that a question is to be about, for the Ask page to take up.
    var askingAbout: UUID?
    /// A question from the menu bar, to be answered in full in the window.
    var wantsAnswerTo: String?

    func askAbout(_ id: UUID) {
        askingAbout = id
        engine.settings.selectedPane = MainWindowView.Pane.ask.rawValue
    }

    /// Names as they are known from every meeting.
    var everybody: [String] { AskEngine.Voices(engine.sessions).everybody }

    private func rebuild() {
        let meetings = readMeetings
        let now = PromiseLedger.build(from: meetings, apart: memory.apart)
        if now != promises { promises = now }
        spotlight?.cancel()
        // Once after many changes, and not for each.
        spotlight = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.refreshSpotlight() }
        }
    }
    @ObservationIgnored private var spotlight: Task<Void, Never>?

    // MARK: Meetings

    func session(_ id: UUID) -> Session? { engine.sessions.first { $0.id == id } }

    private func meetingIsReady(_ id: UUID) {
        // Whatever the user put right in this meeting before stays right, however the
        // transcript was made since.
        let corrections = Corrections.load(id, from: engine.store)
        if !corrections.all.isEmpty { engine.change(id) { _ = corrections.apply(to: &$0) } }
        guard memory.policy.allowed(.analyse) == .automatic, let session = session(id) ?? (try? engine.store.load(id: id)),
              !session.isAlwaysListening, session.duration >= 60, !session.transcript.isEmpty else { return }
        thinking.enqueue(id)
    }

    /// Asked for by hand, so it does not wait for a charger.
    func understand(_ id: UUID) { thinking.enqueue(id, asked: true) }

    func understandRecent(_ count: Int) {
        for session in unread.prefix(count).reversed() { thinking.enqueue(session.id, asked: true) }
    }

    /// Meetings with something to read in them that have not been read.
    var unread: [Session] {
        engine.sessions.filter { insights[$0.id] == nil && !$0.isAlwaysListening && $0.duration >= 60 && !$0.transcript.isEmpty }
    }

    func stage(of id: UUID) -> MeetingPageModel.Stage? {
        switch thinking.status {
        case .reading(id, let fraction, let label): .reading(fraction: fraction, label: label)
        case .failed(id, let why): .failed(why)
        case .unavailable(let health) where thinking.pending.contains(id): .failed(health.explanation)
        default: thinking.pending.contains(id) ? .waiting : nil
        }
    }

    func stopReading(_ id: UUID) { thinking.forget(id) }

    private func adopt(_ found: MeetingInsights) {
        insights[found.sessionID] = found
        if let title = found.title { engine.nameAfterContent(found.sessionID, title) }
        rebuild()
        if let session = session(found.sessionID) { try? shelf.refresh(session, insights: found) }
        onUnderstood(found)
        prepareMeaning()
    }

    /// Set by the parts that act on a finished meeting.
    @ObservationIgnored var onUnderstood: (MeetingInsights) -> Void = { _ in }

    private func forget(_ id: UUID) {
        thinking.forget(id)
        for (key, task) in work where key.hasSuffix(id.uuidString) { task.cancel(); work[key] = nil }
        corrected[id] = nil
        english[id] = nil
        if undoneIn == id { undo = nil }
        // What was done because of it holds its words too, and so do voices and the search.
        let found = Set(insights[id]?.insights.map(\.id) ?? [])
        try? receipts.forget(found)
        memory.answered.subtract(found)
        voices.forgetMeeting(id)
        if FileManager.default.fileExists(atPath: voicesURL.path) { voices.save(to: voicesURL) }
        Task { [engine] in await engine.refreshSearchIndex() }
        activityVersion += 1
        insights[id] = nil
        Task { [meaning] in await meaning.remove(id) }
        // Deleted here means gone from what Claude and ChatGPT can read, too.
        shelf.withdraw(id)
        if player.playing?.session == id { player.stop() }
        rebuild()
    }

    // MARK: People

    private var voicesURL: URL { folder.appendingPathComponent("voices.json") }

    /// Who a voice might be, and why. Only ever a question.
    func guesses(in session: Session) -> [String: NameSuggestion] {
        let people = session.people ?? []
        var found = NameFinder.suggestions(in: session.transcript, people: people, invited: session.invited ?? [])
        if memory.remembersVoices {
            for person in people where person.name == nil && !person.isUser {
                if let name = voices.suggestion(for: person.id, in: session.id) { found[person.id] = NameSuggestion(name: name, reason: "They sound like somebody you have named before.") }
            }
        }
        return found
    }

    func name(_ person: SessionPerson, _ name: String, in id: UUID) {
        engine.namePerson(person.id, as: name, in: id)
        if memory.remembersVoices {
            voices.named(person.id, name, in: id)
            voices.save(to: voicesURL)
        }
        rebuild()
    }

    func setRemembersVoices(_ wanted: Bool) {
        memory.remembersVoices = wanted
        // Off means nothing is kept, and not only that nothing more is added.
        if !wanted { voices = VoiceBook(); try? FileManager.default.removeItem(at: voicesURL) }
    }

    func forgetVoice(_ name: String) { voices.forget(name); voices.save(to: voicesURL) }

    // MARK: What the user says about a finding

    func setState(_ state: InsightState, for insight: Insight, in id: UUID) {
        guard let before = put(state, on: insight.id, in: id) else { return }
        undoneIn = id
        if case .dismissed = state {
            // Only this one thing goes back. Anything decided since stays decided.
            undo = ("Removed “\(insight.text)”", { [weak self] in self?.put(before, on: insight.id, in: id); self?.undo = nil })
        } else { undo = nil }
    }

    /// - Returns: how it was before, or `nil` if nothing was changed.
    @discardableResult
    private func put(_ state: InsightState, on insight: UUID, in id: UUID) -> InsightState? {
        guard var meeting = insights[id], let index = meeting.insights.firstIndex(where: { $0.id == insight }) else { return nil }
        let before = meeting.insights[index].state
        meeting.insights[index].state = state
        return save(meeting) ? before : nil
    }

    func dismissUndo() { undo = nil }
    @ObservationIgnored private var undoneIn: UUID?

    @discardableResult
    func save(_ insights: MeetingInsights, thenRebuild: Bool = true) -> Bool {
        do {
            try InsightStore(store: engine.store).save(insights)
            self.insights[insights.sessionID] = insights
            if thenRebuild { rebuild() }
            if let session = session(insights.sessionID) { try? shelf.refresh(session, insights: insights) }
            return true
        } catch {
            engine.report("That could not be saved: \(error.localizedDescription)")
            return false
        }
    }

    /// Every meeting it came up in, both ways. Un-ticking only the newest left one promise
    /// that was open and done.
    func setDone(_ isDone: Bool, _ promise: Promise) {
        var changed: [UUID: MeetingInsights] = [:]
        for proof in promise.proofs {
            guard var meeting = changed[proof.sessionID] ?? insights[proof.sessionID], let index = meeting.insights.firstIndex(where: { $0.id == proof.insightID }) else { continue }
            meeting.insights[index].state = isDone ? .done : .open
            changed[proof.sessionID] = meeting
        }
        for meeting in changed.values { save(meeting, thenRebuild: false) }
        rebuild()
    }

    // MARK: Putting a line right

    func moments(in session: Session) -> [UnclearMoment] {
        UnclearQueue.make(session: session, insights: insights[session.id], corrections: Corrections.load(session.id, from: engine.store))
    }

    /// Changes a line to what was really said, then looks again at whatever rested
    /// on it.
    func correct(_ lineID: UUID, to text: String, in id: UUID) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let session = session(id), let line = session.transcript.first(where: { $0.id == lineID }), line.text != text || line.certainty != .sure else { return }
        var corrections = Corrections.load(id, from: engine.store)
        corrections.set(text, for: line)
        do { try corrections.save(id, to: engine.store) } catch {
            engine.report("The correction could not be saved: \(error.localizedDescription)")
            return
        }
        let learned = ExpectedWords.learned(from: line.text, to: text)
        if !learned.isEmpty { engine.settings.learnedWords = Array((learned + engine.settings.learnedWords.filter { !learned.contains($0) }).prefix(50)) }
        // Out of date only because of an earlier correction that is still being looked at.
        let wasCurrent = corrected[id]?.isEmpty == false || insights[id]?.transcriptFingerprint == TranscriptIndex.fingerprint(of: session.transcript)
        guard engine.change(id, { _ = corrections.apply(to: &$0) }) != nil else { return }
        // Its English was of the wrong words.
        if english[id]?.removeValue(forKey: lineID) != nil { keepEnglish(id) }
        guard wasCurrent, insights[id] != nil else { return }
        corrected[id, default: []].append(lineID)
        lookAgain(id)
    }

    /// One line after the other, each from what the last one left.
    private func lookAgain(_ id: UUID) {
        guard work["correct\(id.uuidString)"] == nil, let line = corrected[id]?.first, let session = session(id), let known = insights[id] else { return }
        let model = model
        run("correct\(id.uuidString)") { [weak self] in
            let fresh = try? await MeetingAnalyst(model: model).reread(line, in: MeetingText(session: session, deep: nil), known: known, fingerprint: TranscriptIndex.fingerprint(of: session.transcript))
            // Stopped for a recording. It is looked at afterwards.
            guard let self, !Task.isCancelled else { return }
            self.work["correct\(id.uuidString)"] = nil
            // Without the model the meeting is left marked as out of date, which is what
            // it is.
            guard let fresh, let now = self.insights[id], self.session(id) != nil else { self.corrected[id] = nil; return }
            self.save(fresh.addingDecisions(from: now, since: known))
            self.corrected[id]?.removeAll { $0 == line }
            if self.corrected[id]?.isEmpty == true { self.corrected[id] = nil } else { self.lookAgain(id) }
        }
    }

    /// Runs something that needs the model, unless Scribe is recording, and stops it if a
    /// recording starts.
    private func run(_ name: String, _ job: @escaping @MainActor () async -> Void) {
        guard !isBusy, !engine.state.isActive else { return }
        work[name]?.cancel()
        work[name] = Task { await job() }
    }

    // MARK: English

    /// Summaries made before everything in them was put into English, and any for which the
    /// model was not there at the time. One after another, in the background.
    func putIntoEnglish(first id: UUID? = nil) {
        let waiting = (id.map { [$0] } ?? []) + engine.sessions.map(\.id)
        guard work["english"] == nil || id != nil, waiting.contains(where: { insights[$0].map { !EnglishSummary.missing(in: $0).isEmpty } == true }) else { return }
        let model = model
        run("english") { [weak self] in
            for id in waiting {
                guard let self, !Task.isCancelled else { return }
                guard let known = self.insights[id], !EnglishSummary.missing(in: known).isEmpty else { continue }
                // Not while a meeting is being read. Its own turn comes when that is done.
                while self.thinking.status != .idle, !Task.isCancelled, case .reading = self.thinking.status { try? await Task.sleep(for: .seconds(5)) }
                do {
                    let fresh = try await Translator(model: model).summary(known)
                    guard !Task.isCancelled, let now = self.insights[id] else { return }
                    if fresh != known { self.save(fresh.addingDecisions(from: now, since: known)) }
                } catch { break }
            }
            if !Task.isCancelled { self?.work["english"] = nil }
        }
    }

    /// The same for quotes in what another assistant suggested.
    func putSuggestionsIntoEnglish(_ session: Session) {
        guard let found = suggestions(for: session)?.review.new else { return }
        let quotes = Set(found.flatMap(\.evidence).filter { $0.shown == nil }.map(\.quote))
        guard !quotes.isEmpty else { return }
        let model = model
        run("suggested\(session.id.uuidString)") { [weak self] in
            let lines = quotes.map { (id: UUID(), text: $0) }
            guard let done = try? await Translator(model: model).english(lines) else { return }
            for line in lines { if let text = done[line.id], !EnglishText.hasOtherLetters(text) { self?.quotesInEnglish[line.text] = text } }
        }
    }

    // MARK: Asking

    func ask(_ question: String, only id: UUID? = nil, earlier: [String] = []) async throws -> Answer {
        guard !isBusy, !engine.state.isActive else { throw MindError.recording }
        let index = await engine.currentSearchIndex(), known = Array(insights.values), model = model, name = "ask"
        guard !isBusy, !engine.state.isActive else { throw MindError.recording }
        let sessions = engine.sessions, meaning = meaning
        let asking = Task.detached(priority: .userInitiated) { try await AskEngine(model: model, meaning: meaning).ask(question, index: index, insights: known, only: id, earlier: earlier, voices: .init(sessions)) }
        // Kept where a recording can find it, and passed on when Stop is pressed.
        let watch = Task { await withTaskCancellationHandler { _ = await asking.result } onCancel: { asking.cancel() } }
        work[name]?.cancel()
        work[name] = watch
        do { return try await withTaskCancellationHandler { try await asking.value } onCancel: { asking.cancel() } } catch is CancellationError where isBusy { throw MindError.recording }
    }

    // MARK: Meaning

    /// Whether moments can be found by what they mean.
    private(set) var canFindMeaning = false
    /// How many meetings are ready for it.
    private(set) var meaningCount = 0

    /// Reads what is known, and then works out the meetings that are missing, one by one and
    /// only while nothing else needs the Mac.
    func prepareMeaning() {
        guard work["meaning"] == nil else { return }
        let model = OllamaMeaning()
        run("meaning") { [weak self] in
            defer { self?.work["meaning"] = nil }
            guard await model.isReady() else { self?.canFindMeaning = false; return }
            self?.canFindMeaning = true
            guard let self else { return }
            let store = self.engine.store
            for session in self.engine.sessions where !session.transcript.isEmpty {
                guard !Task.isCancelled else { return }
                let words = TranscriptIndex.fingerprint(of: session.transcript), url = store.directory(for: session.id).appendingPathComponent(MeetingMeaning.fileName)
                if await self.meaning.has(session.id, words) { continue }
                if let known = await Task.detached(priority: .utility, operation: { (try? Data(contentsOf: url)).flatMap(MeetingMeaning.init) }).value, known.fingerprint == words {
                    await self.meaning.put(known, for: session.id)
                    self.meaningCount = await self.meaning.count
                    continue
                }
                guard session.duration >= 30, !session.isAlwaysListening, self.isFreeForMeaning else { continue }
                // Never brought back from iCloud for this. Then the words have to do.
                let sound = store.soundIsInCloud(session) ? nil : store.playbackURL(for: session)
                guard let fresh = try? await MeaningIndex.understand(session, fingerprint: words, with: model, clip: { range in sound.flatMap { SoundClip.wave(from: $0, range) } }),
                      !Task.isCancelled, FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) else { continue }
                try? fresh.encoded().write(to: url, options: .atomic)
                await self.meaning.put(fresh, for: session.id)
                self.meaningCount = await self.meaning.count
            }
            await model.unload()
        }
    }

    /// Gives Ollama the model that was just downloaded, and begins.
    func installMeaning() {
        Task {
            let folder = WhisperModelStore.standardDirectory
            do { try await OllamaMeaning().create(from: ModelSet.meaning.files.map { (folder.appendingPathComponent($0.fileName), $0.sha256) }) } catch {
                engine.report("Search by meaning could not be set up in Ollama. Check that it is open, and try again from Ask.")
                return
            }
            prepareMeaning()
        }
    }

    private var isFreeForMeaning: Bool { !isBusy && !engine.state.isActive && engine.deepTranscripts?.isWorking != true && !thinking.isReading && PowerSource.isEnough() }

    /// The likeliest moments by their sound, whatever was written down for them.
    func listenFor(_ question: String, only id: UUID? = nil) async -> [MeaningIndex.Place] {
        guard !isBusy, !engine.state.isActive else { return [] }
        return (try? await meaning.search(question, in: id.map { [$0] }, limit: 8)) ?? []
    }

    private func keepEnglish(_ id: UUID) {
        let folder = engine.store.directory(for: id)
        guard FileManager.default.fileExists(atPath: folder.path), let lines = english[id] else { return }
        try? JSONEncoder().encode(lines).write(to: folder.appendingPathComponent("english.json"), options: .atomic)
    }

    /// Puts a meeting into English to read along with, once, and keeps it.
    func translate(_ session: Session) async {
        let id = session.id, url = engine.store.directory(for: id).appendingPathComponent("english.json")
        let known = english[id] ?? (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([UUID: String].self, from: $0) } ?? [:]
        english[id] = known
        let missing = session.transcript.filter { known[$0.id] == nil }.map { (id: $0.id, text: $0.text) }
        guard !missing.isEmpty, translating[id] == nil, engine.state == .idle else { return }
        translating[id] = 0
        let model = model
        run("translate\(id.uuidString)") { [weak self] in
            defer { self?.translating[id] = nil }
            do {
                let done = try await Translator(model: model).english(missing) { [weak self] fraction, so in
                    Task { @MainActor in
                        guard let self, self.translating[id] != nil else { return }
                        self.translating[id] = fraction
                        self.english[id, default: [:]].merge(so) { $1 }
                    }
                }
                guard let self, self.session(id) != nil else { return }
                self.english[id, default: [:]].merge(done) { $1 }
                self.keepEnglish(id)
            } catch is CancellationError {} catch {
                if !Task.isCancelled { self?.engine.report((error as? MindError)?.explanation ?? "This meeting could not be put into English: \(error.localizedDescription)") }
            }
        }
        if work["translate\(id.uuidString)"] == nil { translating[id] = nil }
    }

    // MARK: For the views

    /// What Scribe has learned from findings that were put aside or ticked.
    var taste: Taste { Taste.learned(from: Array(insights.values), since: memory.tasteSince ?? .distantPast) }

    func forgetTaste() { memory.tasteSince = Date() }

    /// Takes a finding out of the fold that the second opinion put it in.
    func keep(_ insight: Insight, in id: UUID) {
        guard var meeting = insights[id], let index = meeting.insights.firstIndex(where: { $0.id == insight.id }) else { return }
        meeting.insights[index].verdict = .real
        save(meeting)
    }

    func actions(for session: Session) -> InsightActions {
        var actions = InsightActions(play: { [weak self] in self?.play($0, of: session) },
                       isPlaying: { [weak self] in self?.player.isPlaying($0, in: session.id) == true },
                       setState: { [weak self] insight, state in self?.setState(state, for: insight, in: session.id) },
                       copy: Self.copy,
                       reminder: { [weak self] id in
                           guard let self, let action = self.ready(id, in: session) else { return nil }
                           return AnyView(ReminderForm(action: action, assistant: self))
                       },
                       silence: engine.state.isActive ? "Stop recording to listen, or the sound would be recorded too." : nil)
        actions.keep = { [weak self] in self?.keep($0, in: session.id) }
        return actions
    }

    func play(_ evidence: Evidence, of session: Session) {
        player.toggle(evidence, of: session, in: engine.store, isRecording: engine.state.isActive)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// What the user has decided, kept between launches.
struct AssistantMemory: Codable, Equatable {
    var policy = ActionPolicy()
    /// Promises they said are not the same one.
    var apart: Set<PromiseLink> = []
    /// Findings already turned into a reminder, or turned down.
    var answered: Set<UUID> = []
    var timing = BriefTiming()
    var yourName: String?
    var remembersVoices = false
    /// What was learned from before this is forgotten.
    var tasteSince: Date?
    /// Names of meetings and open promises, not what was said.
    var isInSpotlight = true

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        policy = (try? c.decode(ActionPolicy.self, forKey: .policy)) ?? ActionPolicy()
        apart = (try? c.decode(Set<PromiseLink>.self, forKey: .apart)) ?? []
        answered = (try? c.decode(Set<UUID>.self, forKey: .answered)) ?? []
        timing = (try? c.decode(BriefTiming.self, forKey: .timing)) ?? BriefTiming()
        yourName = try? c.decode(String.self, forKey: .yourName)
        remembersVoices = (try? c.decode(Bool.self, forKey: .remembersVoices)) ?? false
        tasteSince = try? c.decode(Date.self, forKey: .tasteSince)
        isInSpotlight = (try? c.decode(Bool.self, forKey: .isInSpotlight)) ?? true
    }

    static func load(from url: URL) -> AssistantMemory {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(AssistantMemory.self, from: $0) } ?? AssistantMemory()
    }

    func save(to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
