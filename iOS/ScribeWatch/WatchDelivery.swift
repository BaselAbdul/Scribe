import Foundation
import Observation
import WatchConnectivity
import os

/// Gets what was recorded to the phone, however long that takes.
///
/// The phone may be in another room, switched off, or out of power until tomorrow. The
/// system carries files across when it can, even with this app closed, and nothing is
/// deleted here until the phone has said that it has the same bytes.
@MainActor
@Observable
final class WatchDelivery {
    static let shared = WatchDelivery()

    private(set) var recordings: [Outbox.Recording] = []

    @ObservationIgnored private let log = Logger(subsystem: "com.scribe.mobile.watchkitapp", category: "Delivery")
    /// When each part was last handed over, so that one whose answer was lost is sent
    /// again, but not every minute.
    @ObservationIgnored private var handedOver: [String: Date] = [:]
    private static let patience: TimeInterval = 600
    /// While it listens. Afterwards everything is handed over, because the system goes on
    /// carrying files when this app no longer runs.
    private static let atOnce = 6

    private init() {}

    var isWaiting: Bool { recordings.contains { $0.sent < $0.made || !$0.isFinished } }

    func pump() {
        let outbox = WatchListener.shared.outbox
        recordings = outbox.recordings
        let session = WCSession.default
        guard session.activationState == .activated else { session.activate(); return }

        var inFlight = Set(session.outstandingFileTransfers.compactMap { $0.file.metadata.flatMap { ListenWire.unpack(ListenPart.self, ListenWire.part, from: $0) }?.key })
        for (key, date) in handedOver where Date().timeIntervalSince(date) < Self.patience { inFlight.insert(key) }
        for part in outbox.waiting(excluding: inFlight).prefix(max(0, (WatchListener.shared.isActive ? Self.atOnce : 200) - session.outstandingFileTransfers.count)) {
            session.transferFile(outbox.file(of: part), metadata: ListenWire.pack(part, as: ListenWire.part))
            handedOver[part.key] = Date()
        }
        let notes = Set(session.outstandingUserInfoTransfers.compactMap { ListenWire.unpack(ListenNote.self, ListenWire.note, from: $0.userInfo)?.id })
        for note in outbox.unsentNotes where !notes.contains(note.id) && (handedOver[note.id.uuidString].map { Date().timeIntervalSince($0) > Self.patience } ?? true) {
            session.transferUserInfo(ListenWire.pack(note, as: ListenWire.note))
            handedOver[note.id.uuidString] = Date()
        }
    }

    func finished(_ part: ListenPart?, error: String?) {
        if let error, let part {
            log.error("part \(part.index) was not carried: \(error, privacy: .public)")
            // Not at once, or a phone that refuses would be asked without end.
            handedOver[part.key] = Date().addingTimeInterval(60 - Self.patience)
            Task { try? await Task.sleep(for: .seconds(61)); pump() }
            return
        }
        pump()
    }

    /// What the phone answered.
    func received(_ message: [String: Any]) {
        let outbox = WatchListener.shared.outbox
        if let receipt = ListenWire.unpack(ListenWire.Receipt.self, ListenWire.receipt, from: message) {
            handedOver["\(receipt.recording.uuidString)-\(receipt.index)"] = nil
            if !outbox.confirm(receipt.recording, receipt.index, checksum: receipt.checksum) { log.error("the phone has a different copy of part \(receipt.index)") }
            outbox.confirmNote(receipt.recording, ifNoteArrived: arrivedNotes)
        }
        if let id = ListenWire.unpack(UUID.self, ListenWire.noteReceipt, from: message) {
            arrivedNotes.insert(id)
            outbox.confirmNote(id)
        }
        pump()
    }

    /// Notes the phone has. A recording is let go when its note and every part are
    /// there, in whichever order the answers come.
    private var arrivedNotes: Set<UUID> {
        get { Set((UserDefaults.standard.stringArray(forKey: "listen.notes") ?? []).compactMap(UUID.init(uuidString:))) }
        set { UserDefaults.standard.set(Array(newValue.map(\.uuidString).suffix(100)), forKey: "listen.notes") }
    }
}

extension Outbox {
    func confirmNote(_ id: UUID, ifNoteArrived arrived: Set<UUID>) { if arrived.contains(id) { confirmNote(id) } }
}
