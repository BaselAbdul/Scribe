import Foundation
import Observation
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeLink
import UIKit
import os

/// Sends recordings to the user's Mac and brings back what it made of them.
///
/// A Mac has the time, the power and the models to do in minutes what a phone cannot do
/// with its screen locked at all.
@MainActor
@Observable
final class MacLink {
    static let shared = MacLink()

    enum Status: Equatable {
        case idle, looking
        case sending(UUID, Double)
        case collecting
        case failed(String)
    }

    private(set) var mac: LinkSecret?
    private(set) var status = Status.idle
    private(set) var lastSync: Date?
    private var record = Record()

    private struct Record: Codable {
        var sent: Set<UUID> = []
        var stamps: [UUID: String] = [:]
        /// What was decided here about single findings and the Mac has not been told.
        var decided: [UUID: [UUID: InsightState]] = [:]
        var gone: Set<UUID> = []
    }

    var isWorking: Bool {
        switch status {
        case .idle, .failed: false
        case .looking, .sending, .collecting: true
        }
    }

    @ObservationIgnored private let log = Logger(subsystem: "com.scribe.mobile", category: "MacLink")
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Which run this is, so that one that was stopped does not tidy up after the next.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacLink", isDirectory: true)
    private var secretFile: URL { folder.appendingPathComponent("mac.json") }
    private var recordFile: URL { folder.appendingPathComponent("record.json") }

    private init() {
        mac = read(LinkSecret.self, secretFile)
        record = read(Record.self, recordFile) ?? Record()
    }

    private func read<T: Decodable>(_ type: T.Type, _ url: URL) -> T? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) } }

    private func write(_ value: some Encodable, _ url: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Pairing

    /// From the code on the Mac's screen, by way of the Camera. Asked about first, since
    /// anybody can make a link, and what is recorded here goes to whoever made this one.
    static func secret(in url: URL) -> LinkSecret? { LinkSecret(url: url) }

    func pair(_ secret: LinkSecret) {
        stopWork()
        mac = secret
        write(secret, secretFile)
        // A Mac that has just been paired has nothing yet.
        record = Record()
        write(record, recordFile)
        sync()
    }

    func forget() {
        stopWork()
        mac = nil
        try? FileManager.default.removeItem(at: secretFile)
    }

    private func stopWork() {
        run += 1
        work?.cancel()
        work = nil
        status = .idle
    }

    // MARK: Sending and collecting

    func isOnMac(_ id: UUID) -> Bool { record.sent.contains(id) }
    func hasResult(_ id: UUID) -> Bool { record.stamps[id] != nil }

    var waiting: Int { AppObjects.engine.sessions.count { !record.sent.contains($0.id) && !$0.isImported && !$0.tracks.isEmpty } }

    func wasDeletedOnMac(_ id: UUID) -> Bool { record.gone.contains(id) }

    func sendAgain(_ id: UUID) {
        record.gone.remove(id)
        record.sent.remove(id)
        record.stamps[id] = nil
        write(record, recordFile)
        sync(isAsked: true)
    }

    /// Something was ticked off here, or ticked back on, and the Mac should know.
    func decided(_ state: InsightState, on insight: UUID, in id: UUID) {
        record.decided[id, default: [:]][insight] = state
        write(record, recordFile)
        syncSoon()
    }

    func syncSoon() {
        guard mac != nil else { return }
        Task { try? await Task.sleep(for: .seconds(1)); sync() }
    }

    /// - Parameter isAsked: whether the user is waiting for it, and so should be told
    ///   when the Mac cannot be found.
    func sync(isAsked: Bool = false) {
        guard let mac, work == nil, AppObjects.engine.state == .idle else { return }
        // A few minutes to finish in, if the phone is put away.
        run += 1
        let this = run
        var assertion = UIBackgroundTaskIdentifier.invalid
        func letGo() { if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion); assertion = .invalid } }
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Scribe to Mac") { [weak self] in
            // iOS ends an app that is still busy after this. Whatever was sent is on the Mac,
            // and the rest goes next time.
            MainActor.assumeIsolated { if self?.run == this { self?.stopWork() }; letGo() }
        }
        work = Task {
            do {
                status = .looking
                let client = try await LinkClient.find(mac, device: UIDevice.current.name)
                defer { client.close() }
                try await sendAll(client)
                status = .collecting
                try await collect(client)
                lastSync = Date()
                status = .idle
            } catch is CancellationError { if run == this { status = .idle } } catch {
                guard run == this else { return letGo() }
                log.error("sync ended: \(String(describing: error), privacy: .public)")
                let error = error as? LinkError
                // Being away from home is not a fault, and is not reported as one.
                status = isAsked || error == .notPaired ? .failed((error ?? .closed).explanation) : .idle
            }
            if run == this { work = nil }
            letGo()
        }
    }

    func dismissProblem() { status = .idle }

    private func sendAll(_ client: LinkClient) async throws {
        let engine = AppObjects.engine
        for session in engine.sessions.reversed() where !record.sent.contains(session.id) && !session.isImported && !session.tracks.isEmpty {
            guard engine.state == .idle else { throw CancellationError() }
            let folder = engine.store.directory(for: session.id), id = session.id
            status = .sending(id, 0)
            let names = ["session.json"] + session.tracks.map(\.fileName)
            let hasNotes = FileManager.default.fileExists(atPath: folder.appendingPathComponent(NoteBook.fileName).path)
            func send(_ names: [String]) async throws {
                let manifest = try await Task.detached { try LinkManifest(id: id, folder: folder, names: names) }.value
                _ = try await client.send(manifest, from: folder) { fraction in
                    Task { @MainActor in if case .sending(id, _) = self.status { self.status = .sending(id, fraction) } }
                }
            }
            do { try await send(names + (hasNotes ? [NoteBook.fileName] : [])) } catch LinkError.refused where hasNotes {
                // A Mac that was not brought up to date yet takes nothing it does not know.
                // The recording matters more than what was jotted down about it.
                try await send(names)
            }
            // Another Mac may have been paired while this one was being sent to.
            try Task.checkCancellation()
            record.sent.insert(id)
            write(record, recordFile)
        }
    }

    private func collect(_ client: LinkClient) async throws {
        let engine = AppObjects.engine, insights = InsightStore(store: engine.store)
        let ids = Dictionary(uniqueKeysWithValues: engine.sessions.filter { record.sent.contains($0.id) && !record.gone.contains($0.id) }.map { ($0.id, record.stamps[$0.id] ?? "") })
        guard !ids.isEmpty else { return }
        let told = record.decided
        let results = try await client.results(for: ids, choices: told.compactMapValues { try? JSONEncoder().encode($0) })
        try Task.checkCancellation()
        // Only what was told. Something may have been ticked while it was on its way.
        for (id, states) in told {
            for (insight, state) in states where record.decided[id]?[insight] == state { record.decided[id]?[insight] = nil }
            if record.decided[id]?.isEmpty == true { record.decided[id] = nil }
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for result in results {
            if result.isGone { record.gone.insert(result.id); continue }
            guard let theirs = SessionStore.decode(result.session), theirs.id == result.id else { continue }
            engine.change(result.id) { mine in
                // A Mac that has not written it down yet has nothing better than what is here.
                if !theirs.transcript.isEmpty, theirs.transcript != mine.transcript {
                    guard (try? engine.store.archiveTranscript(of: mine)) != nil || mine.transcript.isEmpty else { return }
                    mine.transcript = theirs.transcript
                    mine.people = theirs.people
                } else if theirs.transcript == mine.transcript { mine.people = theirs.people }
                if !mine.hasUserTitle { mine.title = theirs.title; mine.titleSource = theirs.titleSource }
            }
            if let data = result.insights, let found = try? decoder.decode(MeetingInsights.self, from: data) {
                // The Mac answers before it has put in what it was just told.
                let kept = found.applying(told[result.id] ?? [:]).applying(record.decided[result.id] ?? [:])
                try? insights.save(kept)
                PhoneLibrary.shared.adopt(kept)
            }
            if let notes = result.notes, (try? JSONDecoder().decode(NoteBook.self, from: notes)) != nil {
                try? notes.write(to: engine.store.directory(for: result.id).appendingPathComponent(NoteBook.fileName), options: .atomic)
            }
            record.stamps[result.id] = result.stamp
        }
        write(record, recordFile)
    }
}
