import AppKit
@preconcurrency import CoreSpotlight
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind

/// Meetings in Spotlight, and actions for Siri and Shortcuts.
@MainActor
extension Assistant {
    private static let domain = "com.scribe.app.meetings"

    /// Gives Siri and Shortcuts something to talk to.
    func openIntentDesk() {
        IntentDesk.start = { [weak self] in
            guard let engine = self?.engine else { return "Scribe is closing." }
            switch engine.state {
            case .recording: return "Scribe is already recording."
            case .paused: engine.resume(); return "Carrying on with the recording."
            case .idle: engine.start()
            default: return "Scribe is still saving the last recording. Try again in a moment."
            }
            for _ in 0..<50 where engine.state != .recording { try? await Task.sleep(for: .milliseconds(100)) }
            return engine.state == .recording ? "Recording." : engine.lastError ?? "The recording could not be started. Open Scribe to see why."
        }
        IntentDesk.stop = { [weak self] in
            guard let engine = self?.engine, engine.state.canStop else { return "Scribe is not recording." }
            engine.stop()
            return "Stopped. The summary will be ready in a few minutes."
        }
        IntentDesk.ask = { [weak self] question in
            do {
                guard let answer = try await self?.ask(question) else { return Answer.notFoundText }
                return answer.notFound ? Answer.notFoundText : answer.lines.map(\.text).joined(separator: " ")
            } catch { return (error as? MindError)?.explanation ?? "The question could not be answered just now." }
        }
        IntentDesk.lastSummary = { [weak self] in
            guard let self, let last = self.engine.sessions.first(where: { self.insights[$0.id]?.brief.isEmpty == false && $0.isSample != true }), let brief = self.insights[last.id]?.brief else { return "No meeting has been read yet." }
            return "\(last.title). " + brief.map(\.text).joined(separator: " ")
        }
    }

    // MARK: Spotlight

    /// Makes what Spotlight knows the same as what there is. Cheap enough to do again after
    /// every change, and then nothing deleted can be left behind.
    func refreshSpotlight() {
        guard CSSearchableIndex.isIndexingAvailable(), Bundle.main.bundleIdentifier == "com.scribe.app" else { return }
        let index = CSSearchableIndex(name: Self.domain)
        guard memory.isInSpotlight else { index.deleteAllSearchableItems { _ in }; return }
        let items = engine.sessions.flatMap { SpotlightEntry.make($0, insights[$0.id]) }.map { entry in
            let facts = CSSearchableItemAttributeSet(contentType: .content)
            facts.title = entry.title
            facts.contentDescription = entry.text
            facts.contentCreationDate = entry.date
            return CSSearchableItem(uniqueIdentifier: entry.id + "|" + entry.sessionID.uuidString, domainIdentifier: Self.domain, attributeSet: facts)
        }
        index.deleteAllSearchableItems { _ in index.indexSearchableItems(items) { _ in } }
    }

    /// Somebody chose a meeting or a promise in Spotlight.
    func openFromSpotlight(_ activity: NSUserActivity) -> Bool {
        guard activity.activityType == CSSearchableItemActionType, let chosen = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, let id = chosen.split(separator: "|").last.flatMap({ UUID(uuidString: String($0)) }) else { return false }
        engine.revealSession(id)
        return true
    }
}
