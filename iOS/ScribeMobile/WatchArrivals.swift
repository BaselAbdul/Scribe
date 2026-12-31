import AVFoundation
import Foundation
import Observation
import ScribeAudio
import ScribeCore
import WatchConnectivity
import os

/// Turns what the watch heard into recordings on this phone.
@MainActor
@Observable
final class WatchArrivals {
    static let shared = WatchArrivals()

    private(set) var arriving: [Inbox.Arriving] = []

    /// Used from the delegate's own thread, because the system takes its file back the
    /// moment the delegate returns.
    nonisolated static let inbox = Inbox(folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FromWatch", isDirectory: true))
    @ObservationIgnored private let log = Logger(subsystem: "com.scribe.mobile", category: "WatchArrivals")
    @ObservationIgnored private var isBuilding = false

    private init() {
        Self.inbox.forgetOldUsed(before: Date().addingTimeInterval(-30 * 86_400))
        arriving = Self.inbox.arriving
    }

    nonisolated static func received(_ url: URL, _ part: ListenPart) {
        let receipt = inbox.accept(url, part)
        // A damaged part is not answered, so the watch keeps it and sends it again.
        if receipt != .damaged { answer(ListenWire.pack(ListenWire.Receipt(recording: part.recording, index: part.index, checksum: part.checksum), as: ListenWire.receipt)) }
        Task { @MainActor in shared.build() }
    }

    nonisolated static func received(_ note: ListenNote) {
        guard inbox.accept(note) else { return }
        answer(ListenWire.pack(note.id, as: ListenWire.noteReceipt))
        Task { @MainActor in shared.build() }
    }

    /// At once if the watch is awake, and otherwise whenever it next is.
    private nonisolated static func answer(_ message: [String: Any]) {
        let session = WCSession.default
        if session.isReachable { session.sendMessage(message, replyHandler: nil) { @Sendable _ in WCSession.default.transferUserInfo(message.compactMapValues { $0 as? Data }) } } else { session.transferUserInfo(message) }
    }

    #if DEBUG
    /// A simulator cannot be sent files by a watch, so this stands in for one: four
    /// parts, out of order, one of them twice and one damaged and sent again.
    func pretend() throws {
        let id = UUID(), box = Outbox(folder: FileManager.default.temporaryDirectory.appendingPathComponent("PretendWatch")), start = Date().addingTimeInterval(-600)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        nonisolated(unsafe) var parts: [ListenPart] = []
        let writer = PartWriter(format: format, partLength: 5, place: { box.openFile(recording: id, index: $0) }) { url, index, from, seconds in
            if let part = try? box.add(url, recording: id, startedAt: start, index: index, start: from, duration: seconds) { parts.append(part) }
        }
        try box.prepare(id)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        for block in 0..<180 {
            buffer.frameLength = 4_800
            for i in 0..<4_800 { buffer.floatChannelData![0][i] = 0.2 * sinf(Float(block * 4_800 + i) * 0.03) }
            writer.write(buffer)
        }
        let count = writer.close()
        Self.received(ListenNote(id: id, startedAt: start, parts: count, duration: 18, marks: [7], gaps: [], ending: .timer))
        var damaged = parts[1]
        damaged.checksum = "0"
        for part in [parts[2], parts[0], damaged, parts[2], parts[3], parts[1]] { Self.received(box.file(of: part), part) }
    }
    #endif

    /// Uses what there is, when the rest is not going to come.
    func useWhatArrived(_ id: UUID) {
        guard !isBuilding, let part = Self.inbox.whatThereIs(id) else { return }
        isBuilding = true
        Task {
            await make(part)
            isBuilding = false
            build()
        }
    }

    func build() {
        arriving = Self.inbox.arriving
        guard !isBuilding else { return }
        isBuilding = true
        Task {
            while let next = Self.inbox.complete.first {
                guard await make(next) else { break }
            }
            isBuilding = false
            arriving = Self.inbox.arriving
        }
    }

    @discardableResult
    private func make(_ finished: Inbox.Finished) async -> Bool {
        let engine = AppObjects.engine, store = engine.store, id = finished.note.id, note = finished.note
        let isLate = (try? store.load(id: id)) != nil
        // Made already, and the app was ended before its parts were put away.
        if isLate, !Self.inbox.isUsed(id) { Self.inbox.close(id); return true }
        let folder = store.directory(for: id), name = "microphone.m4a", sound = folder.appendingPathComponent(name), fresh = folder.appendingPathComponent("arriving.m4a")
        let parts = zip(finished.parts, finished.files).map { (part: $0, url: $1) }
        let length = max(note.duration, finished.parts.last.map { $0.start + $0.duration } ?? 0)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let made = try await Task.detached(priority: .userInitiated) { try ListenJoin.join(parts, duration: length, into: fresh) }.value
            // Sound that would not open is kept beside the recording and not thrown away.
            for part in made.unread {
                guard let from = parts.first(where: { $0.part == part })?.url else { continue }
                let kept = folder.appendingPathComponent("unread-\(part.index).aac")
                try? FileManager.default.removeItem(at: kept)
                try FileManager.default.copyItem(at: from, to: kept)
            }
            if isLate { _ = try FileManager.default.replaceItemAt(sound, withItemAt: fresh) } else { try? FileManager.default.removeItem(at: sound); try FileManager.default.moveItem(at: fresh, to: sound) }
            let gaps = finished.gaps + made.unread.map { ListenNote.Gap(at: $0.start, seconds: $0.duration, reason: "This part could not be read. It is kept in the recording's folder") }
            let bytes = (try? FileManager.default.attributesOfItem(atPath: sound.path)[.size] as? Int64) ?? 0
            var session = Session(id: id, createdAt: note.startedAt, duration: made.duration,
                                  tracks: [.init(source: .microphone, fileName: name, duration: made.duration, sampleRate: made.sampleRate, channelCount: 1, byteCount: bytes, segmentCount: parts.count)],
                                  stopReasonDescription: "\(note.ending.words). Recorded by your Apple Watch.", captureProfile: .microphoneOnly,
                                  interruptions: gaps.isEmpty ? nil : gaps.map { .init(startMediaTime: $0.at, endMediaTime: $0.at + $0.seconds, reason: $0.reason) },
                                  markers: note.marks.isEmpty ? nil : note.marks.map { Marker(mediaTime: $0, source: .watch) })
            // The missing part came after all. The words and the title stay as they are.
            if isLate, var known = try? store.load(id: id) { (known.tracks, known.duration, known.interruptions) = (session.tracks, session.duration, session.interruptions); session = known } else if engine.settings.calendarNaming, let title = engine.calendarTitles.title(at: note.startedAt) { session.title = title; session.titleSource = .calendar }
            try store.save(session)
            if finished.missing.isEmpty { Self.inbox.close(id) } else { Self.inbox.use(id) }
            engine.reloadSessions()
            log.notice("made a recording from \(parts.count) parts")
            MacLink.shared.syncSoon()
            return true
        } catch {
            log.error("could not make a recording: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: isLate ? fresh : folder)
            return false
        }
    }
}
