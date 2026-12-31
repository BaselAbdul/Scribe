import Foundation
import ScribeCore

/// Proof of something Scribe did, with the way back.
public struct Receipt: Codable, Sendable, Equatable, Identifiable {
    public enum Outcome: String, Codable, Sendable { case unfinished, done, failed, undone }
    public enum Undo: Codable, Sendable, Equatable {
        case deleteReminder(String, title: String)
        case deleteEvent(String, title: String)
    }

    public var id: UUID
    public var at: Date
    public var kind: ActionKind
    public var summary: String
    /// The moment it rests on. The words themselves are never kept here, because a
    /// list of what was done is something people show to others.
    public var reason: String
    public var insightID: UUID?
    public var undo: Undo?
    public var outcome: Outcome
    public var canUndo: Bool { outcome == .done && undo != nil }
}

/// The list of everything Scribe did.
///
/// Each line is written before the thing is done and completed after, so a crash in
/// between leaves "did not finish" and never a success that did not happen.
public final class ReceiptStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var receipts: [Receipt]
    private static let most = 500

    public init(url: URL) {
        self.url = url
        receipts = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Receipt].self, from: $0) } ?? []
    }

    /// Newest first.
    public var all: [Receipt] { lock.withLock { receipts } }

    @discardableResult
    public func begin(_ kind: ActionKind, summary: String, insightID: UUID?, heardAt: TimeInterval?) throws -> UUID {
        let reason = heardAt.map { "Because of what you said at \(formatDuration($0))" } ?? "Because you asked"
        let receipt = Receipt(id: UUID(), at: Date(), kind: kind, summary: summary, reason: reason, insightID: insightID, undo: nil, outcome: .unfinished)
        try change { $0.insert(receipt, at: 0) }
        return receipt.id
    }

    public func finish(_ id: UUID, _ outcome: Receipt.Outcome, undo: Receipt.Undo? = nil) throws {
        try change { all in
            guard let index = all.firstIndex(where: { $0.id == id }) else { return }
            all[index].outcome = outcome
            all[index].undo = undo
        }
    }

    public func markUndone(_ id: UUID) throws { try finish(id, .undone) }

    /// The meeting is gone, and with it what was said there. The words of a reminder are
    /// some of them.
    public func forget(_ insights: Set<UUID>) throws {
        guard all.contains(where: { $0.insightID.map(insights.contains) == true }) else { return }
        try change { $0.removeAll { $0.insightID.map(insights.contains) == true } }
    }

    private func change(_ edit: (inout [Receipt]) -> Void) throws {
        try lock.withLock {
            edit(&receipts)
            receipts = Array(receipts.prefix(Self.most))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(receipts).write(to: url, options: .atomic)
        }
    }
}
