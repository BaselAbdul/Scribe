import Foundation
import ScribeCore

/// `insights.json`, beside the recording it is about.
///
/// A file of its own, so that a copy of Scribe that has never heard of insights
/// can go on rewriting `session.json` without erasing them.
public struct InsightStore: Sendable {
    private let sessions: SessionStore

    public init(store: SessionStore) { sessions = store }

    public func url(for id: UUID) -> URL {
        sessions.directory(for: id).appendingPathComponent("insights.json")
    }

    /// `nil` when the meeting has not been understood yet.
    public func load(_ id: UUID) throws -> MeetingInsights? {
        let url = url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MeetingInsights.self, from: Data(contentsOf: url))
    }

    public func save(_ insights: MeetingInsights) throws {
        // Never brings back the folder of a recording that was deleted meanwhile.
        let folder = sessions.directory(for: insights.sessionID), url = url(for: insights.sessionID)
        guard FileManager.default.fileExists(atPath: folder.path) else { throw CocoaError(.fileNoSuchFile) }
        if (try? load(insights.sessionID)) == nil, FileManager.default.fileExists(atPath: url.path) {
            // It may hold choices the user made, so it is set aside, not replaced.
            try? FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(
                "insights.damaged-\(Int(Date().timeIntervalSince1970)).json"))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(insights).write(to: url, options: .atomic)
    }

    public func loadAll(_ ids: some Sequence<UUID>) -> [MeetingInsights] {
        Array(ids).sideBySide { try? load($0) }.compactMap(\.self)
    }
}
