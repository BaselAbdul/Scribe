import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeUI
import SwiftUI

extension Assistant {
    /// What Claude or ChatGPT left through the connector, checked again here.
    func suggestions(for session: Session) -> (review: SuggestionReview, from: InsightAuthor)? {
        let waiting = inbox.waiting(for: session.id)
        guard let from = waiting.first?.from, let known = insights[session.id] else { return nil }
        var review = SuggestionInbox.review(waiting, lines: MeetingText(session: session, deep: nil).lines, existing: known.insights)
        for index in review.new.indices { for at in review.new[index].evidence.indices { review.new[index].evidence[at].english = quotesInEnglish[review.new[index].evidence[at].quote] } }
        return (review, from)
    }

    func accept(_ insight: Insight, in id: UUID) {
        guard var known = insights[id] else { return }
        known.insights.append(insight)
        save(known)
    }

    func clearSuggestions(_ id: UUID) {
        inbox.clear(id)
        activityVersion += 1
    }

    /// Takes the findings out of an answer the user copied, and shows them where the
    /// connector's would be shown.
    func bringBack(_ reply: String, from author: InsightAuthor, into session: Session) {
        let found = SuggestionInbox.parse(reply, from: author)
        guard !found.isEmpty else {
            engine.report("There was no list of findings on the clipboard. In \(author == .chatGPT ? "ChatGPT" : "Claude"), copy the whole answer, including the code block, and try again.")
            return
        }
        for one in found { try? inbox.add(one, to: session.id) }
        activityVersion += 1
    }

    private var inbox: SuggestionInbox { SuggestionInbox(folder: shelf.folder.appendingPathComponent("Inbox")) }

    // MARK: The shelf

    func isShared(_ id: UUID) -> Bool { _ = activityVersion; return shelf.isShared(id) }

    func share(_ session: Session, _ isShared: Bool) {
        if isShared {
            do { try shelf.publish(session, insights: insights[session.id]) } catch { engine.report("This meeting could not be shared: \(error.localizedDescription)") }
        } else { shelf.withdraw(session.id) }
        activityVersion += 1
    }
}

/// What another assistant thinks was missed.
@MainActor
struct SecondOpinionCard: View {
    var session: Session
    @Environment(Assistant.self) private var assistant

    var body: some View {
        let _ = assistant.activityVersion
        if let found = assistant.suggestions(for: session) {
            VStack(alignment: .leading, spacing: Space.medium) {
                Label("Second opinion", systemImage: "arrow.up.forward.app").sectionTitle()
                Text(found.review.summary(from: found.from)).font(.system(size: 14, weight: .medium))
                if found.review.refused > 0 {
                    Text(found.review.refused == 1 ? "1 more was left out, because its words were never said." : "\(found.review.refused) more were left out, because their words were never said.").quiet()
                }
                ForEach(found.review.new) { insight in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(insight.text).font(.system(size: 14))
                        if let evidence = insight.evidence.first { ProofLine(evidence, actions: assistant.actions(for: session)) }
                        Button("Add to Summary") { assistant.accept(insight, in: session.id) }
                    }
                }
                Button("Done") { assistant.clearSuggestions(session.id) }
            }
            .card(isUnderstood: true)
            .task(id: found.review.new.count) { assistant.putSuggestionsIntoEnglish(session) }
        }
    }
}
