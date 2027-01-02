import Foundation
import ScribeCore

/// A meeting as another assistant is allowed to see it.
public struct SharedMeeting: Codable, Sendable, Equatable, Identifiable {
    public struct Line: Codable, Sendable, Equatable {
        public var who: String
        public var text: String
        public var start: TimeInterval
        public var end: TimeInterval
        public var isScreen: Bool
    }
    public struct Finding: Codable, Sendable, Equatable {
        public var kind: String
        public var text: String
        public var owner: String?
        public var due: Date?
        public var isDone: Bool
        public var start: TimeInterval
    }

    public var id: UUID
    public var title: String
    public var date: Date
    public var duration: TimeInterval
    public var people: [String]
    public var lines: [Line]
    public var findings: [Finding]
}

/// The meetings the user has chosen to let Claude and ChatGPT read.
///
/// A copy, kept away from the recordings. Those apps start the connector, so macOS
/// treats it as part of them, and reading the real library would mean giving them
/// the whole Documents folder. This way what they can reach is exactly what was
/// shared, with no audio and no file names in it.
public struct SharedShelf: Sendable {
    public let folder: URL

    public init(folder: URL = Self.standard) { self.folder = folder }

    public static var standard: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Scribe/Shelf", isDirectory: true)
    }

    private func url(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    public func publish(_ session: Session, insights: MeetingInsights?) throws {
        let people = session.people ?? []
        func name(_ id: String?) -> String? { id.map { id in people.first { $0.id == id }?.displayName ?? SessionPerson(id: id).displayName } }
        let attribution = SpeakerAttribution(session: session, segments: session.transcript)
        var lines = session.transcript.map { segment in
            SharedMeeting.Line(who: name(segment.speakerID) ?? attribution.speaker(for: segment).displayName, text: segment.text,
                               start: segment.startMediaTime, end: segment.endMediaTime, isScreen: false)
        }
        lines += (session.screenText ?? []).map { SharedMeeting.Line(who: "On screen", text: $0.text, start: $0.mediaTime, end: $0.mediaTime + 5, isScreen: true) }
        let shared = SharedMeeting(id: session.id, title: session.title, date: session.createdAt, duration: session.duration,
                                   people: people.map(\.displayName), lines: lines.sorted { $0.start < $1.start },
                                   findings: (insights?.insights ?? []).filter { !$0.isDismissed && $0.isProminent }.map {
                                       SharedMeeting.Finding(kind: $0.kind.rawValue, text: $0.text, owner: name($0.ownerID), due: $0.dueDate, isDone: $0.state == .done, start: $0.firstHeard)
                                   })
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try JSONEncoder().encode(shared).write(to: url(session.id), options: .atomic)
    }

    /// Brings a shared meeting up to date. Does nothing for one that is not shared.
    public func refresh(_ session: Session, insights: MeetingInsights?) throws {
        if isShared(session.id) { try publish(session, insights: insights) }
    }

    public func withdraw(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(id))
        SuggestionInbox(folder: folder.appendingPathComponent("Inbox")).clear(id)
    }

    public func isShared(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: url(id).path) }

    public func meeting(_ id: UUID) -> SharedMeeting? {
        (try? Data(contentsOf: url(id))).flatMap { try? JSONDecoder().decode(SharedMeeting.self, from: $0) }
    }

    /// Newest first.
    public func list() -> [SharedMeeting] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }.compactMap(meeting).sorted { $0.date > $1.date }
    }
}
