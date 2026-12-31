import Foundation
import ScribeCore
import ScribeInsight
import UserNotifications

/// Speaks up when a meeting has been read, and in the morning if something is due.
///
/// It says how many and never what, because the screen may be shared.
@MainActor
extension Assistant {

    nonisolated static let categoryPrefix = "brief."

    func start() {
        load()
        phoneDesk.start()
        onUnderstood = { [weak self] found in
            let count = found.insights.count { $0.state == .open && [.commitment, .decision, .openQuestion].contains($0.kind) }
            self?.tell(.meetingRead, count: count, about: found.sessionID)
        }
        Task { [weak self] in
            await self?.checkHealth()
            // Morning is whenever the Mac is first looked at, and once a day.
            while !Task.isCancelled {
                self?.sayGoodMorning()
                self?.lookAhead()
                try? await Task.sleep(for: .seconds(240))
            }
        }
    }

    private func sayGoodMorning(now: Date = Date()) {
        guard (7...12).contains(Calendar.current.component(.hour, from: now)), hasLoaded else { return }
        let today = TodayModel.make(promises: promises, hasInsights: true, unread: 0, now: now)
        tell(.morning, count: today.overdue.count + today.dueToday.count, about: nil)
    }

    /// Ten minutes before a meeting, if something is still open with the people in it.
    ///
    /// Only where the calendar was already allowed for naming recordings. It is not a
    /// reason to ask.
    private func lookAhead(now: Date = Date()) {
        guard engine.settings.calendarNaming, engine.calendarTitles.access == .granted, let next = engine.calendarTitles.next(within: 600, from: now), spokenOf != next.id else { return }
        let words = Set((next.title + " " + next.people.joined(separator: " ")).lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count > 2 })
        let open = promises.filter { promise in
            guard promise.isOpen, let session = promise.proofs.first.flatMap({ session($0.sessionID) }) else { return false }
            let names = (session.people ?? []).compactMap(\.name) + [promise.owner]
            return names.contains { name in name.lowercased().split(separator: " ").contains { words.contains(String($0)) } } || session.title.localizedCaseInsensitiveCompare(next.title) == .orderedSame
        }
        spokenOf = next.id
        tell(.beforeMeeting, count: open.count, about: nil)
    }

    private func tell(_ moment: BriefTiming.Moment, count: Int, about id: UUID?) {
        guard count > 0 else { return }
        var timing = memory.timing
        let decision = timing.decide(moment, at: Date(), isRecording: engine.state.isActive)
        memory.timing = timing
        switch decision {
        case .never: return
        case .later:
            Task { [weak self] in
                while self?.engine.state.isActive == true { try? await Task.sleep(for: .seconds(20)) }
                self?.tell(moment, count: count, about: id)
            }
        case .now:
            let content = UNMutableNotificationContent()
            content.title = "Scribe"
            content.body = BriefTiming.words(moment, count: count)
            content.userInfo = ["moment": moment.rawValue, "session": id?.uuidString ?? ""]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.categoryPrefix + moment.rawValue + (id?.uuidString ?? ""), content: content, trigger: nil))
        }
    }

    /// The user has seen what a notification was about, with or without clicking it.
    func looked(_ moment: BriefTiming.Moment) {
        var timing = memory.timing
        guard !timing.quieted.contains(moment) else { return }
        timing.opened(moment)
        memory.timing = timing
    }

    func wakeNotifications() { for moment in memory.timing.quieted { memory.timing.wake(moment) } }

    /// The user opened one of these.
    func opened(_ info: [String: String]) {
        if let moment = info["moment"].flatMap(BriefTiming.Moment.init) { memory.timing.opened(moment) }
        if let id = info["session"].flatMap(UUID.init(uuidString:)) { engine.revealSession(id) } else { engine.settings.selectedPane = "today" }
    }
}
