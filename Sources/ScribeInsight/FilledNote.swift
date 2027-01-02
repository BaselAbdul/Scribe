import Foundation
import ScribeCore

/// What was said about one of the user's notes, and the words that prove it.
public struct FilledNote: Codable, Sendable, Equatable, Identifiable {
    public var noteID: UUID
    public var text: String
    public var evidence: Evidence
    public var id: UUID { noteID }
    public init(noteID: UUID, text: String, evidence: Evidence) { self.noteID = noteID; self.text = text; self.evidence = evidence }
}

extension Note {
    /// Whether a finding is about what the user wrote down. Then it matters to them, whatever
    /// anybody else thinks of it.
    public func isAbout(_ insight: Insight) -> Bool {
        let mine = Set(EvidenceMatcher.plainWords(text).filter { $0.count > 3 })
        return !mine.isDisjoint(with: EvidenceMatcher.plainWords(insight.text + " " + insight.evidence.map(\.quote).joined(separator: " ")))
    }
}
