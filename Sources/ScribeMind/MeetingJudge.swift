import Foundation
import ScribeCore
import ScribeInsight

/// Asks the model for a second opinion on its own list, all at once and without the meeting.
///
/// Seeing the whole list beside what the meeting was about, it knows that nobody puts the sun
/// on a table. Going through the meeting for the first time, it does not.
struct MeetingJudge: Sendable {
    let model: any ThinkingModel
    /// More at once, and it begins to skip some.
    private static let atOnce = 30

    /// - Parameter taste: what this user has said about findings before.
    func judge(_ insights: [Insight], outline: Outline?, people: [SessionPerson], unclear: Set<UUID>, taste: Taste = Taste()) async throws -> [UUID: Verdict] {
        var verdicts: [UUID: Verdict] = [:], open: [Insight] = []
        for insight in insights { if let known = Judge.byRule(insight, unclear: unclear) { verdicts[insight.id] = known } else { open.append(insight) } }
        for start in stride(from: 0, to: open.count, by: Self.atOnce) {
            let some = Array(open[start..<min(open.count, start + Self.atOnce)])
            struct Reply: Decodable { struct One: Decodable { var number: Int; var verdict: String }; var verdicts: [One] }
            let about = outline.map { "The meeting was about:\n" + $0.parts.map { "- \($0.title): \($0.gist)" }.joined(separator: "\n") + "\n\n" } ?? ""
            let list = some.enumerated().map { index, one in "\(index + 1). \(one.text)" }.joined(separator: "\n")
            do {
                let reply = try await model.ask(Reply.self, system: Prompts.judgeSystem, user: "\(about)\(taste.described)Findings:\n\(Prompts.plain(list))\n\n\(Prompts.judge)", schema: Prompts.judgeSchema, window: 8_192)
                for one in reply.verdicts where some.indices.contains(one.number - 1) { verdicts[some[one.number - 1].id] = Judge.settle(Verdict(rawValue: one.verdict), for: some[one.number - 1], people: people) }
            } catch let error as MindError {
                if case .unavailable = error { throw error }
                // Without an answer everything is shown, as it was before there was a judge.
            }
        }
        return verdicts
    }
}

/// What a user has said about findings, as examples for the judge. It stays on this Mac.
public struct Taste: Sendable, Equatable {
    public static let most = 12
    public var unimportant: [String] = []
    public var kept: [String] = []
    public init(unimportant: [String] = [], kept: [String] = []) { self.unimportant = unimportant; self.kept = kept }

    /// - Parameter since: nothing from before is used. Moved when the user has it forgotten.
    public static func learned(from meetings: [MeetingInsights], since: Date = .distantPast) -> Taste {
        var taste = Taste()
        for meeting in meetings.filter({ $0.createdAt >= since }).sorted(by: { $0.createdAt > $1.createdAt }) {
            for insight in meeting.insights where insight.author == .local {
                if insight.state == .dismissed(.notImportant), taste.unimportant.count < most { taste.unimportant.append(insight.text) }
                if insight.state == .done, taste.kept.count < most { taste.kept.append(insight.text) }
            }
        }
        return taste
    }

    public var isEmpty: Bool { unimportant.isEmpty && kept.isEmpty }

    var described: String {
        guard !isEmpty else { return "" }
        func list(_ texts: [String]) -> String { texts.map { "- \(Prompts.plain(String($0.prefix(160))))" }.joined(separator: "\n") }
        return (unimportant.isEmpty ? "" : "In other meetings this reader put these aside as not important:\n\(list(unimportant))\n\n") + (kept.isEmpty ? "" : "And these mattered to them:\n\(list(kept))\n\n")
    }
}

/// Says what each part of a meeting was about, and puts neighbours together.
struct Outliner: Sendable {
    let model: any ThinkingModel

    /// One part, asked while the model still has it in mind.
    func part(_ chapter: Chapter, record: String, window: Int) async throws -> Outline.Part? {
        struct Reply: Decodable { var title, gist, kind: String }
        do {
            let reply = try await model.ask(Reply.self, system: Prompts.system, user: "\(record)\n\n\(Prompts.part)", schema: Prompts.partSchema, window: window)
            return Outline.Part(start: chapter.start, title: reply.title, gist: reply.gist, isChat: reply.kind == "chat")
        } catch let error as MindError {
            if case .unavailable = error { throw error }
            return nil
        }
    }

    func outline(_ parts: [Outline.Part]) async throws -> Outline? {
        guard !parts.isEmpty else { return nil }
        guard parts.count > 3 else { return Outline.tidy(parts) }
        struct Reply: Decodable { struct One: Decodable { var from: Int; var title, gist, kind: String }; var parts: [One] }
        let list = parts.enumerated().map { "\($0 + 1). \($1.title)\($1.isChat ? " (small talk)" : ""): \($1.gist)" }.joined(separator: "\n")
        guard let reply = try? await model.ask(Reply.self, system: Prompts.outlineSystem, user: "\(Prompts.plain(list))\n\n\(Prompts.outline)", schema: Prompts.outlineSchema, window: 8_192) else {
            try Task.checkCancellation()
            return Outline.tidy(parts)
        }
        let joined = reply.parts.filter { parts.indices.contains($0.from - 1) }.map { Outline.Part(start: parts[$0.from - 1].start, title: $0.title, gist: $0.gist, isChat: $0.kind == "chat") }
        // Everything in one part says nothing.
        return Outline.tidy(joined.count >= min(3, parts.count) ? joined : parts)
    }
}
