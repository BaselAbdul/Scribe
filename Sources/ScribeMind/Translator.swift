import Foundation
import ScribeCore
import ScribeInsight

/// Puts what was said into English, line by line, on this Mac.
///
/// For reading along and never as a record. Findings are always checked against the
/// words as they were spoken.
public struct Translator: Sendable {
    let model: any ThinkingModel
    private static let piece = 30

    public init(model: any ThinkingModel) { self.model = model }

    public func english(_ lines: [(id: UUID, text: String)],
                        progress: @escaping @Sendable (Double, [UUID: String]) -> Void = { _, _ in }) async throws -> [UUID: String] {
        struct Reply: Decodable { struct Line: Decodable { var number: Int; var english: String }; var lines: [Line] }
        let foreign = lines.filter { !EnglishText.isEnglish($0.text) }
        var done: [UUID: String] = [:]
        for start in stride(from: 0, to: foreign.count, by: Self.piece) {
            try Task.checkCancellation()
            let part = Array(foreign[start..<min(start + Self.piece, foreign.count)])
            let text = part.enumerated().map { "[\($0 + 1)] \(Prompts.plain($1.text))" }.joined(separator: "\n")
            do {
                let reply = try await model.ask(Reply.self, system: Prompts.system, user: "\(Prompts.open)\n\(text)\n\(Prompts.close)\n\n\(Prompts.translate)",
                                                schema: Prompts.translateSchema, window: 8_192)
                for line in reply.lines where part.indices.contains(line.number - 1) && !line.english.isEmpty { done[part[line.number - 1].id] = line.english }
            } catch let error as MindError {
                if case .unavailable = error { throw error }
            }
            progress(Double(min(start + Self.piece, foreign.count)) / Double(foreign.count), done)
        }
        return done
    }

    /// A whole summary in English.
    ///
    /// What came back in other letters is asked for once more. Whatever is still not
    /// English after that is left out rather than shown.
    public func summary(_ insights: MeetingInsights) async throws -> MeetingInsights {
        var after = insights
        for _ in 0..<2 {
            let wanted = EnglishSummary.missing(in: after).map { (id: UUID(), text: $0) }
            if wanted.isEmpty { break }
            let texts = Dictionary(uniqueKeysWithValues: wanted.map { ($0.id, $0.text) })
            var english: [String: String] = [:]
            for (id, text) in try await self.english(wanted) where !EnglishText.hasOtherLetters(text) { english[texts[id]!] = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            after = EnglishSummary.filling(after, with: english)
        }
        return after
    }
}
