import ActivityKit
import Foundation
import Observation
import ScribeAudio
import os

/// Keeps the Lock Screen and the Dynamic Island in step with the recorder.
@MainActor
final class ListeningPresence {
    static let shared = ListeningPresence()

    private let log = Logger(subsystem: "com.scribe.mobile", category: "Presence")
    /// By name rather than held, because an activity may not cross between threads.
    private var activity: String?
    private var last: ListeningActivity.ContentState?

    func start() {
        let engine = AppObjects.engine
        // Left over from a run that was ended. It would count for ever.
        let tidied = Task { await Self.end(nil) }

        ListeningCommands.start = { [weak self] in
            guard engine.state == .idle else { return }
            // Or the tidying up would take away the one that is about to be shown.
            await tidied.value
            // Shown first. iOS stops a recording begun this way that is not on show, some
            // time later and without a word, so it is not begun at all.
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                throw ListeningFailure(words: "To listen from here, allow Live Activities for Scribe in Settings. Or open Scribe and press Listen.")
            }
            self?.show(self?.state(of: engine, starting: true))
            guard self?.activity != nil else { throw ListeningFailure(words: "iOS would not show the recording, and stops one that is not shown. Open Scribe and press Listen.") }
            let earlier = engine.micCallbacks
            engine.start()
            // A new microphone counts from nothing, and one that was held open goes on.
            let before = min(earlier, engine.micCallbacks)
            for _ in 0..<80 where engine.micCallbacks <= before { try? await Task.sleep(for: .milliseconds(50)) }
            guard engine.micCallbacks > before else {
                if engine.state != .idle { engine.stop() }
                self?.update()
                throw ListeningFailure(words: engine.lastError ?? "No sound is coming from the microphone.")
            }
            self?.update()
        }
        ListeningCommands.stop = { if engine.state != .idle { engine.stop() } }
        ListeningCommands.togglePause = { if engine.state == .paused { engine.resume() } else { engine.pause() } }
        ListeningCommands.mark = { _ = engine.markCurrentMoment(source: .phone) }
        watch()
    }

    private func watch() {
        withObservationTracking {
            let engine = AppObjects.engine
            _ = (engine.state, engine.currentMarkers.count, engine.remaining == nil)
        } onChange: { Task { @MainActor [weak self] in self?.update(); self?.watch() } }
    }

    private func state(of engine: RecordingEngine, starting: Bool = false) -> ListeningActivity.ContentState {
        let elapsed = starting ? 0 : engine.mediaElapsed
        return .init(isPaused: engine.state == .paused, countsFrom: Date().addingTimeInterval(-elapsed), elapsed: elapsed, endsAt: engine.remaining.map { Date().addingTimeInterval($0) }, marks: engine.currentMarkers.count)
    }

    private func update() {
        let engine = AppObjects.engine
        switch engine.state {
        case .recording, .paused: show(state(of: engine))
        case .idle, .stopping:
            guard let activity else { return }
            self.activity = nil
            last = nil
            Task { await Self.end(activity) }
        }
    }

    private func show(_ state: ListeningActivity.ContentState?) {
        guard let state, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        last = state
        if let activity { Task { await Self.update(activity, state) } } else {
            do { activity = try Activity.request(attributes: ListeningActivity(), content: .init(state: state, staleDate: nil)).id } catch { log.error("no Live Activity: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// - Parameter id: one of them, or `nil` for all.
    private nonisolated static func end(_ id: String?) async {
        for one in Activity<ListeningActivity>.activities where id == nil || one.id == id { await one.end(nil, dismissalPolicy: .immediate) }
    }

    private nonisolated static func update(_ id: String, _ state: ListeningActivity.ContentState) async {
        for one in Activity<ListeningActivity>.activities where one.id == id { await one.update(.init(state: state, staleDate: nil)) }
    }
}

struct ListeningFailure: LocalizedError { var words: String; var errorDescription: String? { words } }
