import Foundation
import Observation
import os
import ScribeCore
import ScribeInsight

/// Reads finished meetings, one at a time, when the Mac has nothing better to do.
///
/// A recording always comes first. The model takes most of the graphics memory, so
/// when one starts the reading is dropped at once and the memory given back, and it
/// carries on afterwards from the last part it finished.
@MainActor
@Observable
public final class ThinkingQueue {

    public enum Status: Equatable, Sendable {
        case idle
        case reading(UUID, fraction: Double, label: String)
        case waitingForPower
        /// Other programs have taken the memory.
        case waitingForMemory
        /// Ollama or its model is missing, and what to do about it.
        case unavailable(Health)
        case failed(UUID, String)
    }

    public var isReading: Bool { if case .reading = status { true } else { false } }

    public enum Reason: Hashable, Sendable { case recording, improving }

    public private(set) var status: Status = .idle
    public private(set) var pending: [UUID] = []

    /// What the user has said about findings, asked for when a reading begins.
    @ObservationIgnored public var taste: () -> Taste = { Taste() }
    @ObservationIgnored public var onFinished: (MeetingInsights) -> Void = { _ in }
    @ObservationIgnored private let log = Logger(subsystem: "com.scribe.app", category: "Thinking")
    @ObservationIgnored private var store: SessionStore
    @ObservationIgnored private var model: any ThinkingModel
    @ObservationIgnored private let hasPower: @Sendable () -> Bool
    @ObservationIgnored private let hasRoom: @Sendable () -> Bool
    /// Some Macs are always a little short of memory, and their meetings are read as well.
    static let patience: TimeInterval = 1_800
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored private var crowdedSince: Date?
    @ObservationIgnored private var held: Set<Reason> = []
    /// Meetings the user asked for by hand, which do not wait for a charger.
    @ObservationIgnored private var asked: Set<UUID> = []
    @ObservationIgnored private var current: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var retry: Task<Void, Never>?

    public init(store: SessionStore, model: any ThinkingModel = OllamaClient(),
                hasPower: @escaping @Sendable () -> Bool = PowerSource.isEnough, hasRoom: @escaping @Sendable () -> Bool = MemoryRoom.isCalm) {
        self.store = store
        self.model = model
        self.hasPower = hasPower
        self.hasRoom = hasRoom
    }

    // MARK: Queue

    public func enqueue(_ id: UUID, asked isAsked: Bool = false) {
        if isAsked { asked.insert(id) }
        guard current?.id != id else { return }
        if !pending.contains(id) { pending.append(id) }
        if isAsked { pending.removeAll { $0 == id }; pending.insert(id, at: 0) }
        startNext()
    }

    public func hold(_ reason: Reason) {
        let isNew = held.insert(reason).inserted, model = model
        // Whoever used it last. It can hold several gigabytes for minutes after a question.
        if isNew || current != nil { Task { await model.unload() } }
        guard let current else { return }
        self.current = nil
        pending.insert(current.id, at: 0)
        status = .idle
        current.task.cancel()
    }

    public func release(_ reason: Reason) {
        held.remove(reason)
        startNext()
    }

    /// The recording was deleted.
    public func forget(_ id: UUID) {
        pending.removeAll { $0 == id }
        asked.remove(id)
        guard let current, current.id == id else { return }
        self.current = nil
        status = .idle
        current.task.cancel()
        startNext()
    }

    /// The library moved.
    public func adopt(_ store: SessionStore) {
        pending.removeAll()
        self.store = store
        if let current { forget(current.id) }
    }

    /// Looks again, for when Ollama was opened or a model finished downloading.
    public func poke() { startNext() }

    public func shutdown() {
        held.insert(.recording)
        retry?.cancel()
        current?.task.cancel()
        current = nil
    }

    private func startNext() {
        guard held.isEmpty, current == nil else { return }
        retry?.cancel()
        while let id = pending.first {
            guard let session = try? store.load(id: id), session.transcript.contains(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) else {
                pending.removeFirst()
                continue
            }
            guard asked.contains(id) || hasPower() else {
                status = .waitingForPower
                tryAgain(after: .seconds(300))
                return
            }
            if !asked.contains(id), !hasRoom() {
                let since = crowdedSince ?? now()
                crowdedSince = since
                if now().timeIntervalSince(since) < Self.patience {
                    status = .waitingForMemory
                    tryAgain(after: .seconds(180))
                    return
                }
            }
            crowdedSince = nil
            pending.removeFirst()
            read(session)
            return
        }
        if case .failed = status { return }
        status = .idle
    }

    private func tryAgain(after delay: Duration) {
        retry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.startNext()
        }
    }

    // MARK: One meeting

    private func read(_ session: Session) {
        let id = session.id, folder = store.directory(for: id), model = model, taste = taste(), insights = InsightStore(store: store)
        let notesURL = folder.appendingPathComponent("insights.partial.json")
        let deepURL = folder.appendingPathComponent("deep-transcript.json")
        status = .reading(id, fraction: 0, label: "Getting ready")
        let startedAt = Date()
        let report: @Sendable (Double, String) -> Void = { [weak self] fraction, label in
            Task { @MainActor [weak self] in
                guard let self, self.current?.id == id, case .reading = self.status else { return }
                self.status = .reading(id, fraction: fraction, label: label)
            }
        }

        let task = Task { [weak self] in
            let health = await model.health()
            guard health == .ready else {
                guard let self, self.current?.id == id else { return }
                self.current = nil
                self.pending.insert(id, at: 0)
                self.status = .unavailable(health)
                self.tryAgain(after: .seconds(120))
                return
            }
            let result: Result<MeetingInsights, any Error>
            do {
                result = .success(try await Self.understand(session, with: model, taste: taste, notes: notesURL, deep: deepURL, progress: report))
            } catch { result = .failure(error) }

            // Stopped, deleted or moved while it was reading. Whoever did that has
            // already put things right.
            guard let self, self.current?.id == id, !Task.isCancelled else { return }
            self.current = nil
            self.asked.remove(id)
            switch result {
            case .success(let fresh):
                // Never recreates the folder of a meeting that is gone.
                guard FileManager.default.fileExists(atPath: folder.path) else { break }
                do {
                    let kept = (try? insights.load(id)).map { $0.map(fresh.keepingChoices) ?? fresh } ?? fresh
                    try insights.save(kept)
                    try? FileManager.default.removeItem(at: notesURL)
                    self.status = .idle
                    self.log.notice("""
                        read \(id.uuidString, privacy: .public) in \(Int(Date().timeIntervalSince(startedAt)), privacy: .public)s: \
                        \(kept.insights.count, privacy: .public) findings
                        """)
                    self.onFinished(kept)
                } catch {
                    self.status = .failed(id, "What was found in this meeting could not be saved: \(error.localizedDescription)")
                }
            case .failure(MindError.unavailable(let health)):
                self.pending.insert(id, at: 0)
                self.status = .unavailable(health)
                self.tryAgain(after: .seconds(120))
                return
            case .failure(let error):
                self.status = .failed(id, (error as? MindError)?.explanation ?? error.localizedDescription)
            }
            self.startNext()
            if self.current == nil { await model.unload() }
        }
        current = (id, task)
    }

    /// Off the main actor: splitting and checking a two-hour meeting is real work.
    private nonisolated static func understand(_ session: Session, with model: any ThinkingModel, taste: Taste, notes: URL, deep: URL,
                                               progress: @escaping @Sendable (Double, String) -> Void) async throws -> MeetingInsights {
        let deepResult = (try? Data(contentsOf: deep)).flatMap { try? JSONDecoder().decode(DeepResult.self, from: $0) }
        let fingerprint = TranscriptIndex.fingerprint(of: session.transcript)
        let earlier = (try? Data(contentsOf: notes)).flatMap { try? JSONDecoder().decode(ReadingNotes.self, from: $0) }
        var analyst = MeetingAnalyst(model: model)
        analyst.taste = taste
        analyst.notes = NoteBook.load(from: notes.deletingLastPathComponent()).notes
        return try await analyst.understand(
            MeetingText(session: session, deep: deepResult), id: session.id, fingerprint: fingerprint, notes: earlier,
            keep: { latest in
                guard FileManager.default.fileExists(atPath: notes.deletingLastPathComponent().path) else { return }
                try? JSONEncoder().encode(latest).write(to: notes, options: .atomic)
            }, progress: progress)
    }
}
