import Foundation
import OSLog
import ScribeAudio
import ScribeCore
import UserNotifications

/// Puts the "shall I record this?" offer in front of somebody who is looking at
/// Zoom rather than at Scribe.
///
/// An in-window banner is not enough on its own and this is the reason why: the
/// moment worth interrupting is the moment a meeting starts, and at that moment
/// Scribe is behind a full-screen conferencing app. A notification is the only
/// surface that reaches there.
///
/// Authorisation is requested lazily — the first time detection is actually
/// turned on — rather than at launch. A recorder that asks for notification
/// permission before it has anything to say trains the user to refuse.
@MainActor
final class MeetingNotifier: NSObject, UNUserNotificationCenterDelegate {

    private let log = Logger(subsystem: "com.scribe.app", category: "meeting-notifier")
    private weak var engine: RecordingEngine?
    private var hasRequestedAuthorisation = false
    private var deliveredIdentifiers: Set<String> = []

    private static let categoryIdentifier = "meeting-offer"
    private enum Action: String {
        case record = "meeting-offer-record"
        case decline = "meeting-offer-decline"
        case silence = "meeting-offer-silence"
        case stop = "meeting-end-stop"
        case keepGoing = "meeting-end-keep"
    }

    private static let endCategoryIdentifier = "meeting-end"

    /// Somebody clicked one of the assistant's own.
    var onOpened: ([String: String]) -> Void = { _ in }

    func attach(to engine: RecordingEngine) {
        self.engine = engine
        UNUserNotificationCenter.current().delegate = self
        registerCategory()
    }

    private func registerCategory() {
        // The three answers the offer has, available without bringing Scribe
        // forward — which matters, because coming forward means covering the
        // meeting the user is trying to join.
        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [
                UNNotificationAction(identifier: Action.record.rawValue,
                                     title: "Record", options: []),
                UNNotificationAction(identifier: Action.decline.rawValue,
                                     title: "Not now", options: []),
                UNNotificationAction(identifier: Action.silence.rawValue,
                                     title: "Never for this app", options: []),
            ],
            intentIdentifiers: [],
            options: [])
        // The counterpart at the other end of the meeting. "Keep recording" is
        // listed first deliberately: it is the safe answer, and the one a
        // half-read notification should fall towards.
        let end = UNNotificationCategory(
            identifier: Self.endCategoryIdentifier,
            actions: [
                UNNotificationAction(identifier: Action.keepGoing.rawValue,
                                     title: "Keep recording", options: []),
                UNNotificationAction(identifier: Action.stop.rawValue,
                                     title: "Stop and save", options: []),
            ],
            intentIdentifiers: [],
            options: [])
        UNUserNotificationCenter.current().setNotificationCategories([category, end])
    }

    /// Asks for permission, once, when detection is switched on.
    func requestAuthorisationIfNeeded() {
        guard !hasRequestedAuthorisation else { return }
        hasRequestedAuthorisation = true
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let error {
                        self.log.error("notification authorisation failed: \(error.localizedDescription, privacy: .public)")
                    }
                    // Refusal is not a failure of the feature, so it does not
                    // raise a problem banner. The in-window offer still works;
                    // it just will not reach past a full-screen meeting.
                    if !granted {
                        self.engine?.report(
                            "Scribe can still offer to record in its own window, but without "
                            + "notification permission it cannot reach you while you are in a "
                            + "meeting. You can grant it in System Settings › Notifications.")
                    }
                }
            }
    }

    /// Delivers the offer, unless this one has already been delivered.
    func present(_ offer: RecordingEngine.MeetingOffer) {
        guard !deliveredIdentifiers.contains(offer.id) else { return }
        deliveredIdentifiers.insert(offer.id)

        let content = UNMutableNotificationContent()
        content.title = "\(offer.appName) just opened the microphone"
        let what = offer.title.map { "\u{201C}\($0)\u{201D}" } ?? "this meeting"
        content.body = offer.startsIn == nil ? "Record \(what)?" : "Scribe is about to record \(what) by itself. Choose Not Now if it should not."
        content.categoryIdentifier = Self.categoryIdentifier
        content.sound = .default
        content.interruptionLevel = .timeSensitive

        let request = UNNotificationRequest(identifier: offer.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                self?.log.error("could not deliver meeting offer: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// One side of a recording is silent. Worth interrupting for, because afterwards nothing
    /// can be done about it.
    func present(_ notice: TrackHealth.Notice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.advice
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "track-\(notice.rawValue)", content: content, trigger: nil))
    }

    /// Delivers the proposal to stop, once the call appears to be over.
    ///
    /// Not `.timeSensitive`, unlike the offer at the start. Missing the start
    /// of a meeting loses the recording; missing this one costs a few minutes
    /// of an empty room, and the recording keeps running until it is answered.
    /// Interrupting somebody at that price would be the wrong trade.
    func presentEnd(_ offer: RecordingEngine.MeetingEndOffer) {
        guard !deliveredIdentifiers.contains(offer.id) else { return }
        deliveredIdentifiers.insert(offer.id)

        let content = UNMutableNotificationContent()
        content.title = "\(offer.appName) left the call"
        // The deadline is stated once, as a duration, rather than counted down:
        // a notification cannot be updated in place without replacing it, and a
        // stack of nine notifications counting down from sixty is worse than
        // one that says what is going to happen. The menu bar does the ticking.
        if let deadline = offer.deadline {
            let seconds = max(0, Int(deadline.timeIntervalSince(offer.raisedAt).rounded()))
            content.body = "Still recording. Stopping in \(formatDuration(TimeInterval(seconds))) "
                         + "unless you keep it going."
        } else {
            content.body = "Still recording. Stop and save this recording?"
        }
        content.categoryIdentifier = Self.endCategoryIdentifier
        content.sound = .default
        content.interruptionLevel = .timeSensitive

        let request = UNNotificationRequest(identifier: offer.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                self?.log.error("could not deliver the stop proposal: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Pulls a delivered offer back once it has been answered elsewhere, so the
    /// banner and the notification never disagree about whether there is a
    /// question outstanding.
    func withdraw(_ identifier: String) {
        UNUserNotificationCenter.current()
            .removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Shown even when Scribe happens to be frontmost, because the alternative
    /// is an offer that silently does not appear in exactly the case where the
    /// user is watching.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = Action(rawValue: response.actionIdentifier)
        let content = response.notification.request
        let info = content.identifier.hasPrefix(Assistant.categoryPrefix) ? content.content.userInfo.reduce(into: [String: String]()) { $0["\($1.key)"] = "\($1.value)" } : nil
        await MainActor.run {
            if let info { self.onOpened(info); return }
            guard let engine = self.engine else { return }
            switch action {
            case .record:
                engine.acceptMeetingOffer()
            case .silence:
                engine.declineMeetingOfferAndSilenceApp()
            case .decline:
                engine.declineMeetingOffer()
            case .stop:
                engine.acceptMeetingEndOffer()
            case .keepGoing:
                engine.declineMeetingEndOffer()
            case nil:
                // Tapping the body rather than an action. Treated as "show me",
                // not as an answer: the offer stays up in the window.
                break
            }
        }
    }
}
