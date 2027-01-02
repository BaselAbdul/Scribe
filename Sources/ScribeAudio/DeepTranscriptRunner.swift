// macOS only: iOS has no way to run a second program, and no second track to
// make one worthwhile.
#if os(macOS)

import Foundation
import Observation
import os
import ScribeCore
import ScribeTranscribe

/// Runs the deep transcript helper over finished recordings, one at a time.
///
/// **A recording always comes first.** The helper loads several speech models and
/// saturates the GPU, which is exactly what a machine in the middle of a meeting
/// cannot spare. So `hold()` kills it outright rather than asking it to finish,
/// and the recording it was working on goes back to the front of the queue. That
/// costs a few minutes of repeated work and never a second of audio.
///
/// It is a separate program for the same reason. A crash inside a model takes the
/// process down with it, and this way the process it takes down is not the one
/// holding a meeting.
@MainActor
@Observable
public final class DeepTranscriptRunner {

    public enum Status: Sendable, Equatable {
        case idle
        /// This copy of Scribe was built without the helper.
        case unavailable
        case waitingForAudio(UUID)
        case running(UUID, stage: String, fraction: Double)
        case finished(UUID)
        /// The transcript is unchanged, and why.
        case failed(UUID, String)
    }

    public enum AudioState: Sendable, Equatable { case ready, downloading, missing }

    public private(set) var status: Status {
        didSet {
            switch status {
            case .finished(let id), .failed(let id, _): asked.remove(id); postponed.remove(id); onSettled(id)
            default: break
            }
            if isWorking != wasWorking { wasWorking = isWorking; onWorking(isWorking) }
        }
    }
    public var isWorking: Bool { if case .running = status { true } else { false } }
    @ObservationIgnored private var wasWorking = false
    /// Told when a recording has been dealt with, whether or not it was improved.
    @ObservationIgnored public var onSettled: (UUID) -> Void = { _ in }
    /// Whether voices should be worked out as well. Off unless the user asked.
    @ObservationIgnored public var wantsVoices: () -> Bool = { false }
    @ObservationIgnored public var onVoices: (UUID, [String: [Float]]) -> Void = { _, _ in }
    /// Told when it starts and stops using the machine.
    @ObservationIgnored public var onWorking: (Bool) -> Void = { _ in }
    public enum Moment: Sendable, Equatable { case good, needsPower, needsRoom }
    /// Whether this is a good moment for something nobody is waiting for: enough power, and
    /// enough memory.
    @ObservationIgnored public var moment: () -> Moment = { .good }
    /// Told once for each recording that has to wait for a better moment, which can be hours.
    /// Whatever can be done without the better words should not wait for them.
    @ObservationIgnored public var onPostponed: (UUID) -> Void = { _ in }
    @ObservationIgnored private var postponed: Set<UUID> = []
    /// Some Macs are always short of memory. They slow down a little, and get good transcripts.
    static let roomPatience: TimeInterval = 1_800
    @ObservationIgnored private var crowdedSince: Date?
    @ObservationIgnored var now: () -> Date = { Date() }

    private func isTime() -> Bool {
        switch moment() {
        case .good: crowdedSince = nil; return true
        case .needsPower: crowdedSince = nil; return false
        case .needsRoom:
            let since = crowdedSince ?? now()
            crowdedSince = since
            return now().timeIntervalSince(since) >= Self.roomPatience
        }
    }
    /// Those the user asked for by hand, which wait for nothing.
    @ObservationIgnored private var asked: Set<UUID> = []
    /// Recordings waiting their turn, including one that was interrupted.
    public private(set) var pending: [UUID] = []
    public var isAvailable: Bool { helper != nil && hasModels }
    /// Nothing is in the way except a download.
    public var canBeMadeAvailable: Bool { helper != nil && !hasModels }
    private var hasModels: Bool
    @ObservationIgnored private let needs: ModelSet
    /// After a download, or when somebody opens the settings.
    public func lookForModels() { hasModels = needs.isInstalled(in: models) }

    @ObservationIgnored private let log = Logger(subsystem: "com.scribe.app", category: "DeepTranscript")
    @ObservationIgnored private var store: SessionStore
    @ObservationIgnored private let helper: URL?
    @ObservationIgnored private let models: URL
    @ObservationIgnored private let audioState: @Sendable (URL) -> AudioState
    @ObservationIgnored private let onReplaced: @MainActor (Session) -> Void
    @ObservationIgnored private var isHeld = false
    @ObservationIgnored private var current: (id: UUID, process: Process)?
    @ObservationIgnored private var retry: Task<Void, Never>?

    private static let cloudRetry: Duration = .seconds(60)
    @ObservationIgnored var momentRetry: Duration = .seconds(300)
    /// How long the helper gets to stop by itself.
    private static let patience: Duration = .milliseconds(300)

    public init(store: SessionStore,
                helper: URL? = DeepTranscriptRunner.bundledHelper,
                models: URL,
                needs: ModelSet = .improving,
                audioState: @escaping @Sendable (URL) -> AudioState = DeepTranscriptRunner.audioState,
                onReplaced: @escaping @MainActor (Session) -> Void) {
        self.store = store
        self.helper = helper
        self.models = models
        self.needs = needs
        hasModels = needs.isInstalled(in: models)
        self.audioState = audioState
        self.onReplaced = onReplaced
        status = helper == nil ? .unavailable : .idle
    }

    /// Its recognisers need macOS 26, and the rest of Scribe does not.
    public nonisolated static var bundledHelper: URL? {
        guard #available(macOS 26, *) else { return nil }
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/scribe-deep")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    // MARK: Queue

    public func enqueue(_ id: UUID, asked isAsked: Bool = false) {
        guard isAvailable else { return }
        if isAsked { asked.insert(id) }
        guard current?.id != id else { return }
        if isAsked {
            // Before those that wait for a better moment, and behind those that were asked for
            // earlier.
            pending.removeAll { $0 == id }
            pending.insert(id, at: pending.firstIndex { !asked.contains($0) } ?? pending.endIndex)
        } else if pending.contains(id) { return } else { pending.append(id) }
        startNext()
    }

    /// A recording is starting. Stops the helper and keeps its place in the queue.
    public func hold() {
        isHeld = true
        guard let current else { return }
        self.current = nil
        pending.insert(current.id, at: 0)
        status = .idle
        log.notice("deep pass stopped for a recording: \(current.id.uuidString, privacy: .public)")
        Self.stop(current.process)
    }

    /// The recording is over and saved.
    public func release() {
        isHeld = false
        startNext()
    }

    /// The recording was deleted.
    public func forget(_ id: UUID) {
        pending.removeAll { $0 == id }
        guard let current, current.id == id else { return }
        self.current = nil
        status = .idle
        Self.stop(current.process)
        startNext()
    }

    /// The library moved. What was queued belongs to the folder it left.
    public func adopt(_ store: SessionStore) {
        let running = current?.id
        pending.removeAll()
        self.store = store
        if let running { forget(running) }
    }

    /// The app is quitting. Nothing is lost: the live transcript is already saved.
    public func shutdown() {
        isHeld = true
        retry?.cancel()
        if let current { kill(current.process.processIdentifier, SIGKILL) }
        current = nil
    }

    private func startNext() {
        guard !isHeld, current == nil, let helper else { return }
        retry?.cancel()
        while let id = pending.first {
            guard let session = try? store.load(id: id) else {
                // Deleted while it waited, which is an answer rather than a fault.
                pending.removeFirst()
                continue
            }
            let audio = session.tracks.map { audioState(store.url(for: $0, in: session)) }
            if audio.isEmpty || audio.contains(.missing) {
                pending.removeFirst()
                fail(id, "The audio for this recording is missing, so its transcript was left as it is.")
                continue
            }
            if audio.contains(.downloading) {
                status = .waitingForAudio(id)
                retry = Task { [weak self] in
                    try? await Task.sleep(for: Self.cloudRetry)
                    guard !Task.isCancelled else { return }
                    self?.startNext()
                }
                return
            }
            guard asked.contains(id) || isTime() else {
                if postponed.insert(id).inserted { onPostponed(id) }
                retry = Task { [weak self, momentRetry] in
                    try? await Task.sleep(for: momentRetry)
                    guard !Task.isCancelled else { return }
                    self?.startNext()
                }
                return
            }
            pending.removeFirst()
            run(session, with: helper)
            return
        }
    }

    // MARK: One pass

    private func run(_ session: Session, with helper: URL) {
        let id = session.id
        let folder = store.directory(for: id)
        // One file per pass, and outside the library. A pass that was stopped is
        // still tidying up after itself when the next one starts, and a fixed name
        // would have it delete the new pass's work.
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("scribe-deep-\(UUID().uuidString).json")
        let fingerprint = TranscriptIndex.fingerprint(of: session.transcript)

        let process = Process()
        let pipe = Pipe()
        process.executableURL = helper
        process.arguments = ["transcribe", "--session", folder.path,
                             "--models", models.path, "--out", output.path] + (wantsVoices() ? ["--voices"] : [])
        process.standardOutput = pipe
        // The speech libraries describe what they load at length. None of it is
        // meant for anybody, and a pipe nobody reads eventually blocks the writer.
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .utility

        let (exits, exited) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = {
            exited.yield($0.terminationReason == .exit ? $0.terminationStatus : -1)
            exited.finish()
        }
        do {
            try process.run()
        } catch {
            fail(id, "The transcript helper could not be started: \(error.localizedDescription)")
            startNext()
            return
        }
        current = (id, process)
        status = .running(id, stage: "starting", fraction: 0)
        log.notice("deep pass started: \(id.uuidString, privacy: .public)")

        let startedAt = Date()
        Task { [weak self] in
            var reported: String?
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    switch DeepEvent(line: line) {
                    case .progress(let stage, let fraction):
                        guard let self, self.current?.process === process else { break }
                        self.status = .running(id, stage: stage, fraction: fraction)
                    case .failed(let message): reported = message
                    case .done, nil: break
                    }
                }
            } catch {
                // The exit status below says what happened.
            }
            var code: Int32 = -1
            for await value in exits { code = value }
            defer { try? FileManager.default.removeItem(at: output) }
            // Stopped for a recording. `hold()` has already put it back.
            guard let self, self.current?.process === process else { return }
            self.current = nil
            self.log.notice("""
                deep pass ended with \(code, privacy: .public) after \
                \(Int(Date().timeIntervalSince(startedAt)), privacy: .public)s: \
                \(id.uuidString, privacy: .public)
                """)
            if let reported {
                self.fail(id, reported)
            } else if code != 0 {
                self.fail(id, "The transcript helper stopped unexpectedly, so the original "
                            + "transcript was kept. You can try again.")
            } else {
                self.finish(id, output: output, fingerprint: fingerprint)
            }
            self.startNext()
        }
    }

    private func finish(_ id: UUID, output: URL, fingerprint: String) {
        do {
            var deep = try DeepResult.read(from: Data(contentsOf: output))
            // Taken out before anything is kept beside the recording, which may be in
            // iCloud. A voice print belongs in one place, on this Mac.
            if let voices = deep.voices {
                deep.voices = nil
                try deep.encoded().write(to: output, options: .atomic)
                if wantsVoices() { onVoices(id, voices) }
            }
            let session = try DeepSwap.apply(deep, to: id, in: store, startedFrom: fingerprint)
            let kept = store.directory(for: id).appendingPathComponent("deep-transcript.json")
            _ = try? FileManager.default.removeItem(at: kept)
            try? FileManager.default.moveItem(at: output, to: kept)
            // First, because being finished is what makes the corrections go back in, and
            // this would put the uncorrected transcript over them.
            onReplaced(session)
            status = .finished(id)
        } catch DeepSwap.Problem.changedMeanwhile {
            // Somebody re-transcribed or edited it. Start over from what is there.
            pending.append(id)
            status = .idle
        } catch let refusal as DeepAcceptance.Refusal {
            fail(id, refusal.explanation)
        } catch {
            fail(id, "The new transcript could not be used, so the original was kept. You can try again.")
        }
    }

    private func fail(_ id: UUID, _ message: String) {
        status = .failed(id, message)
        log.error("deep pass changed nothing for \(id.uuidString, privacy: .public)")
    }

    /// Asks, then insists. A model busy on the GPU does not notice being asked.
    private static func stop(_ process: Process) {
        let pid = process.processIdentifier
        process.terminate()
        Task.detached {
            try? await Task.sleep(for: patience)
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    /// Whether a recording's audio is here, on its way, or gone.
    ///
    /// Asking for the download is the point. Reading an evicted file blocks until
    /// iCloud delivers it, and the helper would sit there looking busy.
    public nonisolated static func audioState(of url: URL) -> AudioState {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard values?.isUbiquitousItem == true, values?.ubiquitousItemDownloadingStatus == .notDownloaded else {
            return .ready
        }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        return .downloading
    }
}

/// Puts an accepted deep transcript in the live one's place.
public enum DeepSwap {

    public enum Problem: Error, Equatable {
        /// The transcript is not the one the helper was started for.
        case changedMeanwhile
    }

    /// Archives, then replaces. In that order, and only if the first worked.
    ///
    /// The recording is read again rather than carried through the pass, because
    /// minutes have gone by and it may have been renamed or marked since.
    @discardableResult
    public static func apply(_ deep: DeepResult,
                             to id: UUID,
                             in store: SessionStore,
                             startedFrom fingerprint: String) throws -> Session {
        var session = try store.load(id: id)
        guard TranscriptIndex.fingerprint(of: session.transcript) == fingerprint else {
            throw Problem.changedMeanwhile
        }
        try DeepAcceptance.judge(live: session.transcript, deep: deep,
                                 sessionID: id, duration: session.duration).get()
        try store.archiveTranscript(of: session)
        session.people = PeopleMapper.keepingNames(of: session.people ?? [], session.transcript, on: deep.people, deep.segments)
        session.transcript = deep.segments
        try store.save(session)
        return session
    }
}
#endif
