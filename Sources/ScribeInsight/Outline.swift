import Foundation

/// What a meeting was about, part by part.
public struct Outline: Codable, Sendable, Equatable {
    public struct Part: Codable, Sendable, Equatable, Identifiable {
        public var start: TimeInterval
        /// Two to six words.
        public var title: String
        /// One sentence.
        public var gist: String
        /// Weather, family, waiting for somebody.
        public var isChat: Bool
        public var id: TimeInterval { start }

        public init(start: TimeInterval, title: String, gist: String, isChat: Bool = false) {
            self.start = start
            self.title = title
            self.gist = gist
            self.isChat = isChat
        }
    }

    public var parts: [Part]
    public init(parts: [Part]) { self.parts = parts }

    public static let most = 9

    /// In order, from the beginning, with short titles, and no more than can be taken in at a
    /// glance.
    public static func tidy(_ parts: [Part]) -> Outline {
        var parts = parts.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.sorted { $0.start < $1.start }.map { part in
            var part = part
            let words = part.title.split(whereSeparator: \.isWhitespace)
            part.title = words.prefix(6).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .,:;-"))
            part.gist = part.gist.trimmingCharacters(in: .whitespacesAndNewlines)
            return part
        }
        // Two of chat in a row are one.
        parts = parts.reduce(into: []) { all, part in if let last = all.last, last.isChat && part.isChat || last.title.lowercased() == part.title.lowercased() { return }; all.append(part) }
        // Too many: the one that lasted shortest goes into the one before it.
        while parts.count > most {
            let lengths = parts.indices.dropFirst().map { index in (index, (index + 1 < parts.count ? parts[index + 1].start : parts[index].start + 120) - parts[index].start) }
            parts.remove(at: lengths.min { $0.1 < $1.1 }!.0)
        }
        // It covers everything, so the first part begins where the meeting does.
        if !parts.isEmpty { parts[0].start = 0 }
        return Outline(parts: parts)
    }
}
