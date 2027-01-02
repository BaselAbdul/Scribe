import Foundation
import ScribeCore
import ScribeInsight

/// Looks up what was said about the user's own notes.
struct NoteFiller: Sendable {
    let model: any ThinkingModel
    /// How far from a note its subject may have come up. People write things down late, and
    /// ahead of asking.
    private static let around: TimeInterval = 240
    private static let atOnce = 8

    func fill(_ notes: [Note], in meeting: MeetingText) async throws -> [FilledNote] {
        var out: [FilledNote] = []
        // Notes near each other are about the same stretch of talk.
        var groups: [[Note]] = []
        for note in notes.sorted(by: { $0.mediaTime < $1.mediaTime }) {
            if let first = groups.last?.first, note.mediaTime - first.mediaTime < 300, groups[groups.count - 1].count < Self.atOnce { groups[groups.count - 1].append(note) } else { groups.append([note]) }
        }
        for group in groups {
            try Task.checkCancellation()
            let from = group[0].mediaTime - Self.around, to = group[group.count - 1].mediaTime + Self.around
            let lines = meeting.lines.filter { $0.end >= from && $0.start <= to }
            guard !lines.isEmpty else { continue }
            struct Reply: Decodable { struct One: Decodable { var number: Int; var text, quote: String }; var notes: [One] }
            let list = group.enumerated().map { "\($0 + 1). (\(formatDuration($1.mediaTime))) \(Prompts.plain($1.text))" }.joined(separator: "\n")
            do {
                let reply = try await model.ask(Reply.self, system: Prompts.system, user: "\(Prompts.record(lines, people: meeting.people))\n\n\(Prompts.notes)\n\nThe notes:\n\(list)", schema: Prompts.notesSchema, window: 12_288)
                for one in reply.notes where group.indices.contains(one.number - 1) && !out.contains(where: { $0.noteID == group[one.number - 1].id }) {
                    let text = one.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, let evidence = EvidenceMatcher.match(quote: one.quote, in: lines), evidence.origin == .speech || meeting.isSpokenAbout(evidence) else { continue }
                    out.append(FilledNote(noteID: group[one.number - 1].id, text: text, evidence: evidence))
                }
            } catch let error as MindError {
                if case .unavailable = error { throw error }
                // The notes are there as they were written.
            }
        }
        return out
    }
}
