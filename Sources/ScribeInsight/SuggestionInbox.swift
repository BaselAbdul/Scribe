import Foundation
import ScribeCore

/// Something another assistant thinks was in a meeting.
public struct Suggestion: Codable, Sendable, Equatable {
    public var kind: String
    public var text: String
    public var quote: String
    public var from: InsightAuthor

    public init(kind: String, text: String, quote: String, from: InsightAuthor) {
        self.kind = kind
        self.text = text
        self.quote = quote
        self.from = from
    }
}

public struct SuggestionReview: Sendable, Equatable {
    /// Real, and not found before.
    public var new: [Insight]
    public var agreed: Int
    /// Quotes that nobody said.
    public var refused: Int

    public func summary(from author: InsightAuthor) -> String {
        let name = author == .chatGPT ? "ChatGPT" : "Claude"
        let found = new.isEmpty ? "nothing new" : "\(new.count) \(new.count == 1 ? "thing" : "things") Scribe missed"
        return "\(name) found \(found) and agrees on \(agreed)."
    }
}

/// Where another assistant's findings wait to be looked at.
///
/// Nothing here is a finding until it has passed the same check as Scribe's own and
/// the user has said yes. A better model is still a model.
public struct SuggestionInbox: Sendable {
    private let folder: URL
    private static let most = 100

    public init(folder: URL = SharedShelf.standard.appendingPathComponent("Inbox")) { self.folder = folder }

    private func url(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    public func waiting(for id: UUID) -> [Suggestion] {
        (try? Data(contentsOf: url(id))).flatMap { try? JSONDecoder().decode([Suggestion].self, from: $0) } ?? []
    }

    public func add(_ suggestion: Suggestion, to id: UUID) throws {
        var all = waiting(for: id)
        guard !all.contains(suggestion), all.count < Self.most else { return }
        all.append(suggestion)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(all).write(to: url(id), options: .atomic)
    }

    public func clear(_ id: UUID) { try? FileManager.default.removeItem(at: url(id)) }

    public static func review(_ suggestions: [Suggestion], lines: [EvidenceLine], existing: [Insight]) -> SuggestionReview {
        var review = SuggestionReview(new: [], agreed: 0, refused: 0)
        for one in suggestions {
            guard let kind = InsightKind(rawValue: one.kind), !one.text.isEmpty,
                  let evidence = EvidenceMatcher.match(quote: one.quote, in: lines) else { review.refused += 1; continue }
            let isKnown = (existing + review.new).contains { known in
                known.kind == kind && known.evidence.contains { !Set($0.lineIDs).isDisjoint(with: evidence.lineIDs) }
            }
            if isKnown { review.agreed += 1 } else {
                // Quoted without its "not", it says the opposite of what was said.
                let isDenied = (kind == .decision || kind == .commitment) && EvidenceMatcher.leftOutNot(one.quote, evidence)
                review.new.append(Insight(kind: kind, text: String(one.text.prefix(300)), evidence: [evidence], author: one.from, certainty: isDenied ? .unclear : .likely))
            }
        }
        return review
    }

    /// Picks the findings out of a pasted answer, whatever was written around them.
    public static func parse(_ reply: String, from author: InsightAuthor) -> [Suggestion] {
        struct Loose: Decodable { var kind, text, quote: String? }
        var start = reply.startIndex
        while let open = reply[start...].firstIndex(of: "["), let close = reply.lastIndex(of: "]"), open < close {
            if let found = try? JSONDecoder().decode([Loose].self, from: Data(reply[open...close].utf8)) {
                return found.compactMap { one in
                    guard let kind = one.kind, let text = one.text, let quote = one.quote else { return nil }
                    return Suggestion(kind: kind, text: text, quote: quote, from: author)
                }
            }
            start = reply.index(after: open)
        }
        return []
    }
}
