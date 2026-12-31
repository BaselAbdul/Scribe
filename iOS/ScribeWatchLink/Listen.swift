import AVFoundation
import CryptoKit
import Foundation

// Listening on the watch: how long for, in what pieces, and what has reached the
// phone. Built into the watch, the phone and, for its tests, the Mac.

/// How long to listen.
enum ListenLimit: Int, Codable, Sendable, CaseIterable, Identifiable {
    case untilStopped = 0, quarter = 900, half = 1_800, hour = 3_600, hourAndHalf = 5_400, twoHours = 7_200

    var id: Self { self }
    var seconds: TimeInterval? { self == .untilStopped ? nil : TimeInterval(rawValue) }

    var title: String {
        switch self {
        case .untilStopped: "Until I stop"
        case .quarter: "15 minutes"
        case .half: "30 minutes"
        case .hour: "1 hour"
        case .hourAndHalf: "1½ hours"
        case .twoHours: "2 hours"
        }
    }
}

/// Counts what was recorded, without the pauses.
struct ListenClock: Codable, Sendable, Equatable {
    var startedAt: Date
    var limit: TimeInterval?
    private var pausedAt: Date?
    private var paused: TimeInterval = 0

    init(startedAt: Date, limit: TimeInterval?) {
        self.startedAt = startedAt
        self.limit = limit
    }

    var isPaused: Bool { pausedAt != nil }
    func elapsed(at now: Date) -> TimeInterval { max(0, (pausedAt ?? now).timeIntervalSince(startedAt) - paused) }
    func remaining(at now: Date) -> TimeInterval? { limit.map { max(0, $0 - elapsed(at: now)) } }
    func isOver(at now: Date) -> Bool { limit.map { elapsed(at: now) >= $0 } ?? false }

    mutating func pause(at now: Date) { if pausedAt == nil { pausedAt = now } }

    mutating func resume(at now: Date) {
        guard let pausedAt else { return }
        paused += max(0, now.timeIntervalSince(pausedAt))
        self.pausedAt = nil
    }

    mutating func extend(by seconds: TimeInterval) { limit = limit.map { $0 + seconds } }

    /// A moment that a system timer can count from, so the watch face keeps time
    /// while the app is asleep.
    func countsFrom(at now: Date) -> Date { now.addingTimeInterval(-elapsed(at: now)) }
}

/// Notices a microphone that has stopped without anybody saying so.
struct SoundWatch: Sendable {
    private static let patience: TimeInterval = 3
    private var written: TimeInterval = -1
    private var since: Date?
    private var looked: Date?

    /// - Parameter written: how much has been recorded so far.
    mutating func hasStopped(written: TimeInterval, at now: Date) -> Bool {
        // A long time between two looks means that this app was asleep, and says
        // nothing about the microphone.
        let slept = looked.map { now.timeIntervalSince($0) > 10 } ?? true
        looked = now
        if written > self.written || slept || since == nil { self.written = written; since = now; return false }
        return now.timeIntervalSince(since ?? now) >= Self.patience
    }

    mutating func reset() { self = SoundWatch() }
}

/// One piece of a recording, as it travels to the phone.
struct ListenPart: Codable, Sendable, Hashable {
    var recording: UUID
    var startedAt: Date
    var index: Int
    var start: TimeInterval
    var duration: TimeInterval
    var bytes: Int
    var checksum: String

    var key: String { "\(recording.uuidString)-\(index)" }
}

/// Everything about a recording that is not its sound. Sent when it ends.
struct ListenNote: Codable, Sendable, Equatable {
    struct Gap: Codable, Sendable, Equatable {
        var at: TimeInterval
        var seconds: TimeInterval
        var reason: String
    }

    enum Ending: String, Codable, Sendable {
        case stopped, timer, battery, space, interrupted
        /// The watch went off, or the system ended the app.
        case cutOff

        var words: String {
            switch self {
            case .stopped: "Stopped on your watch"
            case .timer: "Your timer ended"
            case .battery: "Your watch was running out of battery"
            case .space: "Your watch was running out of room"
            case .interrupted: "The watch needed the microphone for something else"
            case .cutOff: "The watch went off while listening"
            }
        }
    }

    var id: UUID
    var startedAt: Date
    var parts: Int
    var duration: TimeInterval
    var marks: [TimeInterval]
    var gaps: [Gap]
    var ending: Ending
}

/// The sound itself.
enum ListenSound {
    /// AAC frames one after another with nothing to finish at the end. An `.m4a` keeps
    /// its index until it is closed, so one cut off by a flat battery holds nothing.
    static let fileExtension = "aac"
    /// Two minutes. Short enough to be on the phone soon after it was said.
    static let partLength: TimeInterval = {
        #if DEBUG
        // So that a test does not have to take two minutes to see one part.
        let asked = UserDefaults.standard.double(forKey: "ListenPart")
        if asked > 0 { return asked }
        #endif
        return 120
    }()

    static func settings(sampleRate: Double) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: sampleRate >= 32_000 ? 48_000 : 32_000]
    }

    static func duration(of url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    static func checksum(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - On the watch

/// What has been recorded and is not yet safely on the phone.
///
/// Every part is a file with a card beside it, so whatever happens to the app, what
/// is on disk is the whole truth. A part is deleted only when the phone has answered
/// with the same checksum.
final class Outbox: @unchecked Sendable {
    struct Recording: Equatable, Identifiable {
        var id: UUID
        var startedAt: Date
        var made: Int
        var sent: Int
        var isFinished: Bool
    }

    private struct Card: Codable { var part: ListenPart; var isConfirmed: Bool }

    private let folder: URL
    private let lock = NSLock()

    init(folder: URL) { self.folder = folder }

    private func home(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func name(_ index: Int) -> String { String(format: "%04d", index) }
    private func card(_ id: UUID, _ index: Int) -> URL { home(id).appendingPathComponent("\(name(index)).json") }
    private func noteURL(_ id: UUID) -> URL { home(id).appendingPathComponent("note.json") }
    func file(of part: ListenPart) -> URL { home(part.recording).appendingPathComponent("\(name(part.index)).\(ListenSound.fileExtension)") }

    /// Where a part is written while it is being recorded.
    func openFile(recording id: UUID, index: Int) -> URL { home(id).appendingPathComponent("open-\(name(index)).\(ListenSound.fileExtension)") }

    func prepare(_ id: UUID) throws { try FileManager.default.createDirectory(at: home(id), withIntermediateDirectories: true) }

    @discardableResult
    func add(_ url: URL, recording id: UUID, startedAt: Date, index: Int, start: TimeInterval, duration: TimeInterval) throws -> ListenPart {
        try lock.withLock {
            try prepare(id)
            guard let checksum = ListenSound.checksum(of: url) else { throw CocoaError(.fileReadCorruptFile) }
            let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            let part = ListenPart(recording: id, startedAt: startedAt, index: index, start: start, duration: duration, bytes: bytes, checksum: checksum)
            let place = file(of: part)
            // One that was found without its card is there already.
            if place.standardizedFileURL != url.standardizedFileURL {
                try? FileManager.default.removeItem(at: place)
                try FileManager.default.moveItem(at: url, to: place)
            }
            // Written last. A sound with no card is found again by `rescue`; a card with
            // no sound would be a promise that cannot be kept.
            try WatchLink.encoder.encode(Card(part: part, isConfirmed: false)).write(to: card(id, index), options: .atomic)
            return part
        }
    }

    func finish(_ note: ListenNote) throws {
        try prepare(note.id)
        try WatchLink.encoder.encode(note).write(to: noteURL(note.id), options: .atomic)
    }

    // MARK: What is left to send

    private func read<T: Decodable>(_ type: T.Type, _ url: URL) -> T? { (try? Data(contentsOf: url)).flatMap { try? WatchLink.decoder.decode(type, from: $0) } }

    private var ids: [UUID] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap(UUID.init(uuidString:))
    }

    private func files(_ id: UUID, _ kind: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: home(id), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == kind }
    }

    private func sounds(_ id: UUID) -> [URL] { files(id, ListenSound.fileExtension) }

    private func cards(_ id: UUID) -> [Card] {
        files(id, "json").filter { $0.lastPathComponent != "note.json" }.compactMap { read(Card.self, $0) }.sorted { $0.part.index < $1.part.index }
    }

    /// Oldest recording first, and its parts in order.
    func waiting(excluding inFlight: Set<String>) -> [ListenPart] {
        lock.withLock {
            ids.flatMap(cards).filter { !$0.isConfirmed && !inFlight.contains($0.part.key) }.map(\.part).sorted { ($0.startedAt, $0.index) < ($1.startedAt, $1.index) }
        }
    }

    var unsentNotes: [ListenNote] { lock.withLock { ids.compactMap { read(ListenNote.self, noteURL($0)) } } }

    var recordings: [Recording] {
        lock.withLock {
            ids.compactMap { id in
                let cards = cards(id), note = read(ListenNote.self, noteURL(id))
                guard let startedAt = note?.startedAt ?? cards.first?.part.startedAt else { return nil }
                return Recording(id: id, startedAt: startedAt, made: cards.count, sent: cards.count { $0.isConfirmed }, isFinished: note != nil)
            }.sorted { $0.startedAt < $1.startedAt }
        }
    }

    // MARK: What the phone has answered

    /// - Returns: whether that settled it. A different checksum means the phone holds
    ///   something else, and the part stays here to be sent again.
    @discardableResult
    func confirm(_ id: UUID, _ index: Int, checksum: String) -> Bool {
        lock.withLock {
            guard var known = read(Card.self, card(id, index)), known.part.checksum == checksum else { return false }
            known.isConfirmed = true
            guard (try? WatchLink.encoder.encode(known).write(to: card(id, index), options: .atomic)) != nil else { return false }
            try? FileManager.default.removeItem(at: file(of: known.part))
            return true
        }
    }

    /// The phone has the note as well, and with it the whole recording. Any sound still
    /// here is sound it does not have, with or without a card.
    func confirmNote(_ id: UUID) {
        lock.withLock { if sounds(id).isEmpty, cards(id).allSatisfy(\.isConfirmed) { try? FileManager.default.removeItem(at: home(id)) } }
    }

    /// For a recording that ended before there was anything to hear.
    func discardIfEmpty(_ id: UUID) { lock.withLock { if sounds(id).isEmpty { try? FileManager.default.removeItem(at: home(id)) } } }

    // MARK: After a crash

    /// Finds sound that has no card, because the app ended while it was being written or
    /// just after, and gives any recording without an ending one.
    ///
    /// Nothing is deleted here except a few bytes with no sound in them.
    func rescue(active: UUID?, duration: (URL) -> TimeInterval = ListenSound.duration) {
        for id in ids where id != active {
            // After a restart and before the first unlock nothing can be read. It is all
            // still there, and there is a next time.
            guard files(id, "json").allSatisfy({ (try? Data(contentsOf: $0)) != nil }) else { continue }
            let known = lock.withLock { cards(id) }
            var parts = known.map(\.part)
            let startedAt = parts.first?.startedAt ?? ((try? FileManager.default.attributesOfItem(atPath: home(id).path)[.creationDate]) as? Date) ?? Date()
            let lost = sounds(id).compactMap { file -> (index: Int, file: URL)? in
                Int(file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "open-", with: "")).map { ($0, file) }
            }.filter { one in !known.contains { file(of: $0.part).lastPathComponent == one.file.lastPathComponent } }.sorted { $0.index < $1.index }
            for (number, file) in lost {
                guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe).count else { continue }
                var seconds = duration(file)
                if seconds <= 0.5 {
                    // Less than half a second, or sound that will not open. The second
                    // kind is sent as it is, because the phone can at least keep it.
                    guard bytes > 4_000 else { try? FileManager.default.removeItem(at: file); continue }
                    if seconds <= 0 { seconds = Double(bytes) * 8 / 48_000 }
                }
                let index = parts.contains { $0.index == number } ? (parts.map(\.index).max() ?? -1) + 1 : number
                let start = parts.filter { $0.index < index }.map { $0.start + $0.duration }.max() ?? 0
                if let part = try? add(file, recording: id, startedAt: startedAt, index: index, start: start, duration: seconds) { parts.append(part) }
            }
            if parts.isEmpty { discardIfEmpty(id); continue }
            let count = (parts.map(\.index).max() ?? -1) + 1
            var note = lock.withLock { read(ListenNote.self, noteURL(id)) } ?? ListenNote(id: id, startedAt: startedAt, parts: 0, duration: parts.map { $0.start + $0.duration }.max() ?? 0, marks: [], gaps: [], ending: .cutOff)
            if note.parts < count { note.parts = count; try? finish(note) }
        }
    }
}

// MARK: - On the phone

/// Parts that have come from the watch and are not a recording yet.
final class Inbox: @unchecked Sendable {
    enum Receipt: Equatable { case stored, alreadyHere, damaged }

    struct Finished: Equatable {
        var note: ListenNote
        var files: [URL]
        var parts: [ListenPart]
        var missing: [Int]
        var gaps: [ListenNote.Gap]
    }

    struct Arriving: Equatable, Identifiable {
        var id: UUID
        var startedAt: Date
        var have: Int
        /// `nil` while the watch is still listening.
        var of: Int?
        var lastCame: Date

        /// The rest may be on its way for a long time, from a watch that is charging in
        /// another room. Going on without it is for when nothing moves any more.
        func isStuck(at now: Date) -> Bool { of != nil && now.timeIntervalSince(lastCame) > 1_800 }
    }

    private let folder: URL
    private let lock = NSLock()

    init(folder: URL) { self.folder = folder }

    private func home(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func file(_ id: UUID, _ index: Int) -> URL { home(id).appendingPathComponent(String(format: "%04d.\(ListenSound.fileExtension)", index)) }
    private func card(_ id: UUID, _ index: Int) -> URL { home(id).appendingPathComponent(String(format: "%04d.json", index)) }
    private func noteURL(_ id: UUID) -> URL { home(id).appendingPathComponent("note.json") }
    private func usedURL(_ id: UUID) -> URL { home(id).appendingPathComponent("used") }
    private var doneURL: URL { folder.appendingPathComponent("done.json") }

    private func read<T: Decodable>(_ type: T.Type, _ url: URL) -> T? { (try? Data(contentsOf: url)).flatMap { try? WatchLink.decoder.decode(type, from: $0) } }
    private var done: [UUID] { read([UUID].self, doneURL) ?? [] }

    /// Must be called before the system takes its file back, which is as soon as the
    /// delegate returns.
    func accept(_ url: URL, _ part: ListenPart) -> Receipt {
        lock.withLock {
            if done.contains(part.recording) { return .alreadyHere }
            if let known = read(ListenPart.self, card(part.recording, part.index)), known.checksum == part.checksum { return .alreadyHere }
            guard ListenSound.checksum(of: url) == part.checksum else { return .damaged }
            do {
                try FileManager.default.createDirectory(at: home(part.recording), withIntermediateDirectories: true)
                let place = file(part.recording, part.index)
                try? FileManager.default.removeItem(at: place)
                try FileManager.default.copyItem(at: url, to: place)
                try WatchLink.encoder.encode(part).write(to: card(part.recording, part.index), options: .atomic)
                return .stored
            } catch { return .damaged }
        }
    }

    /// - Returns: whether it is safe here, so that the watch may be told so.
    @discardableResult
    func accept(_ note: ListenNote) -> Bool {
        lock.withLock {
            guard !done.contains(note.id), note.parts > 0 else { return true }
            do {
                try FileManager.default.createDirectory(at: home(note.id), withIntermediateDirectories: true)
                try WatchLink.encoder.encode(note).write(to: noteURL(note.id), options: .atomic)
                return true
            } catch { return false }
        }
    }

    private var ids: [UUID] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap(UUID.init(uuidString:)) }

    private func parts(_ id: UUID) -> [ListenPart] {
        ((try? FileManager.default.contentsOfDirectory(at: home(id), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != "note.json" }.compactMap { read(ListenPart.self, $0) }.sorted { $0.index < $1.index }
    }

    /// Recordings with nothing missing.
    var complete: [Finished] { lock.withLock { ids.compactMap(whole).filter(\.missing.isEmpty) } }
    /// One recording with whatever has come, for when the rest is not coming.
    func whatThereIs(_ id: UUID) -> Finished? { lock.withLock { whole(id) } }

    private func whole(_ id: UUID) -> Finished? {
        let parts = parts(id)
        guard let first = parts.first, let last = parts.last else { return nil }
        let note = read(ListenNote.self, noteURL(id)) ?? ListenNote(id: id, startedAt: first.startedAt, parts: Int.max, duration: last.start + last.duration, marks: [], gaps: [], ending: .cutOff)
        let count = note.parts == Int.max ? last.index + 1 : note.parts, have = Set(parts.map(\.index))
        // Without its note a recording is still being made, and so is never complete.
        let missing = (0..<count).filter { !have.contains($0) } + (note.parts == Int.max ? [count] : [])
        let gaps = missing.filter { $0 < count }.map { index -> ListenNote.Gap in
            let before = parts.last { $0.index < index }.map { $0.start + $0.duration } ?? 0
            let after = parts.first { $0.index > index }?.start ?? note.duration
            return ListenNote.Gap(at: before, seconds: max(0, after - before), reason: "This part never arrived from the watch")
        }
        return Finished(note: note, files: parts.map { file(id, $0.index) }, parts: parts, missing: missing, gaps: note.gaps + gaps)
    }

    var arriving: [Arriving] {
        lock.withLock {
            ids.compactMap { id in
                let parts = parts(id), note = read(ListenNote.self, noteURL(id))
                guard !isUsedNow(id), let startedAt = note?.startedAt ?? parts.first?.startedAt else { return nil }
                return Arriving(id: id, startedAt: startedAt, have: parts.count, of: note?.parts, lastCame: lastCame(id))
            }.sorted { $0.startedAt < $1.startedAt }
        }
    }

    private func lastCame(_ id: UUID) -> Date {
        ((try? FileManager.default.contentsOfDirectory(at: home(id), includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max() ?? .distantPast
    }

    // MARK: Going on without the rest

    private func isUsedNow(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: usedURL(id).path) }
    func isUsed(_ id: UUID) -> Bool { lock.withLock { isUsedNow(id) } }

    /// There is a recording made of what had come. The parts stay, so that the rest can
    /// still complete it, because the watch deletes a part once it has been answered.
    func use(_ id: UUID) { lock.withLock { _ = FileManager.default.createFile(atPath: usedURL(id).path, contents: nil) } }

    /// A month later nothing more is coming, and what there was is in the recording.
    func forgetOldUsed(before date: Date) {
        for id in lock.withLock({ ids.filter { isUsedNow($0) && lastCame($0) < date } }) { close(id) }
    }

    /// It is a recording now. Its parts go, and late copies of them are answered and
    /// thrown away.
    func close(_ id: UUID) {
        lock.withLock {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? WatchLink.encoder.encode(Array((done + [id]).suffix(200))).write(to: doneURL, options: .atomic)
            try? FileManager.default.removeItem(at: home(id))
        }
    }
}
