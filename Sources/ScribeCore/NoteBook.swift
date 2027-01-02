import Foundation

/// Something the user typed while a meeting was going on.
public struct Note: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var text: String
    /// Where in the recording it was written.
    public var mediaTime: TimeInterval
    public init(id: UUID = UUID(), text: String, mediaTime: TimeInterval) { self.id = id; self.text = text; self.mediaTime = mediaTime }
}

/// The notes of one meeting, in a file of their own.
///
/// Never part of `session.json`, which has one writer, and never part of the transcript: they
/// are what the user thought, and not what anybody said.
public struct NoteBook: Codable, Sendable, Equatable {
    public static let fileName = "notes.json"
    public private(set) var notes: [Note] = []
    public init() {}

    public static func load(from folder: URL) -> NoteBook {
        (try? Data(contentsOf: folder.appendingPathComponent(fileName))).flatMap { try? JSONDecoder().decode(NoteBook.self, from: $0) } ?? NoteBook()
    }

    public func save(to folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// Said when a note was added from somewhere else than the page that shows them.
    public static let changed = Notification.Name("scribe.notes.changed")

    /// Adds one line to what is in the file now. Two places may write notes of the same meeting,
    /// and neither may write over the other's.
    @discardableResult
    public static func append(_ text: String, at time: TimeInterval, in folder: URL) -> Bool {
        var book = load(from: folder)
        let before = book.notes.count
        book.add(text, at: time)
        guard book.notes.count > before, (try? book.save(to: folder)) != nil else { return false }
        NotificationCenter.default.post(name: changed, object: folder)
        return true
    }

    public mutating func add(_ text: String, at time: TimeInterval) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        notes.append(Note(text: text, mediaTime: time))
        notes.sort { $0.mediaTime < $1.mediaTime }
    }

    /// Emptied is taken out.
    public mutating func change(_ id: UUID, to text: String) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { notes.remove(at: index) } else { notes[index].text = text }
    }
}
