import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import SwiftUI

/// A question asked from the menu bar. The same answers as in the window, and the first three.
@MainActor
@Observable
final class QuickAsk {
    struct Row: Identifiable, Equatable {
        var id = UUID()
        var text: String
        var evidence: Evidence?
        var meeting: UUID?
    }
    enum Stage: Equatable { case none, asking, answered([Row], of: Int), failed(String) }

    private let assistant: Assistant
    private(set) var question = ""
    private(set) var stage = Stage.none
    @ObservationIgnored private var work: Task<Void, Never>?

    static let most = 3
    static let ideas = ["What did I promise this week?", "What did we decide this week?"]

    init(_ assistant: Assistant) { self.assistant = assistant }

    func clear() { work?.cancel(); work = nil; if stage != .none { stage = .none }; if !question.isEmpty { question = "" } }

    func ask(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 else { return }
        work?.cancel()
        question = text
        if let known = known(text) { stage = known; return }
        stage = .asking
        work = Task {
            do {
                let answer = try await assistant.ask(text)
                guard !Task.isCancelled else { return }
                stage = .answered(answer.lines.prefix(Self.most).map { Row(text: $0.text, evidence: $0.evidence, meeting: $0.sessionID) }, of: answer.lines.count)
            } catch {
                guard !Task.isCancelled else { return }
                stage = .failed((error as? MindError)?.explanation ?? "The question could not be answered: \(error.localizedDescription)")
            }
        }
    }

    /// What every meeting was read for anyway needs no thinking, and has all of it.
    private func known(_ text: String) -> Stage? {
        guard !assistant.insights.isEmpty, let question = StandingQuestion.read(text, people: assistant.everybody) else { return nil }
        var rows: [Row] = []
        switch question.about {
        case .mine, .theirs:
            rows = question.promises(among: assistant.promises).map { Row(text: $0.isMine ? $0.text : "\($0.owner): \($0.text)", evidence: $0.proofs.first?.evidence, meeting: $0.proofs.first?.sessionID) }
        case .decisions, .open, .risks:
            for one in question.findings(among: assistant.readMeetings) { rows += one.insights.map { Row(text: $0.text, evidence: $0.evidence.first, meeting: one.meeting.id) } }
        }
        return .answered(Array(rows.prefix(Self.most)), of: rows.count)
    }
}
