import AVFoundation
import Observation
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import UIKit

/// What is known about the meetings on this phone, for every screen that shows it.
@MainActor
@Observable
final class PhoneLibrary {
    static let shared = PhoneLibrary()

    private(set) var insights: [UUID: MeetingInsights] = [:]
    private(set) var promises: [Promise] = []
    private(set) var undo: (label: String, action: () -> Void)?
    let player = SessionPlayer()

    private var store: InsightStore { InsightStore(store: AppObjects.engine.store) }

    func load() {
        let ids = AppObjects.engine.sessions.map(\.id).filter { insights[$0] == nil }, store = store
        Task {
            let found = await Task.detached { store.loadAll(ids) }.value
            for one in found { insights[one.sessionID] = one }
            rebuild()
        }
    }

    func adopt(_ found: MeetingInsights) { insights[found.sessionID] = found; rebuild() }

    private func rebuild() {
        promises = PromiseLedger.build(from: AppObjects.engine.sessions.compactMap { session in
            insights[session.id].map { LedgerMeeting(id: session.id, title: session.title, date: session.createdAt, people: session.people ?? [], insights: $0) }
        })
    }

    /// - Returns: how it was before.
    @discardableResult
    private func put(_ state: InsightState, on insight: UUID, in id: UUID) -> InsightState? {
        guard let meeting = insights[id], let before = meeting.insights.first(where: { $0.id == insight })?.state, (try? store.save(meeting.applying([insight: state]))) != nil else { return nil }
        insights[id] = meeting.applying([insight: state])
        MacLink.shared.decided(state, on: insight, in: id)
        return before
    }

    func setState(_ state: InsightState, for insight: Insight, in id: UUID) {
        guard let before = put(state, on: insight.id, in: id) else { return }
        rebuild()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // Only this one goes back. Anything decided since stays decided.
        if case .dismissed = state { undo = ("Removed", { [weak self] in self?.put(before, on: insight.id, in: id); self?.rebuild(); self?.undo = nil }) } else { undo = nil }
    }

    func setDone(_ isDone: Bool, _ promise: Promise) {
        for proof in promise.proofs { put(isDone ? .done : .open, on: proof.insightID, in: proof.sessionID) }
        rebuild()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func dismissUndo() { undo = nil }

    func actions(for session: Session) -> InsightActions {
        let engine = AppObjects.engine
        return InsightActions(play: { [player] evidence in
            guard let url = engine.store.playbackURL(for: session) else { return }
            if player.isPlaying(evidence, in: session.id) { player.stop() } else { player.play(url: url, id: session.id, range: ProofRange.around(evidence, duration: session.duration)) }
        }, isPlaying: { [player] in player.isPlaying($0, in: session.id) }, setState: { [weak self] in self?.setState($1, for: $0, in: session.id) }, copy: { UIPasteboard.general.string = $0 },
                              silence: engine.state != .idle ? "Stop recording to listen, or the sound would be recorded too." : nil)
    }
}
