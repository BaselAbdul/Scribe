import Foundation
import ScribeAudio
import UIKit
import UserNotifications
import WatchConnectivity
import os

/// The notification the phone posts when the wrist asked it to record and it
/// could not.
///
/// This does not defeat the background-start restriction and does not pretend
/// to. iOS will not let a suspended app switch the microphone on, and nothing
/// here changes that. What it changes is the cost of the failure: instead of
/// "take the phone out, unlock it, find Scribe, open it, tap record", the user
/// gets one tap on a notification that does the last four steps.
///
/// The recording still begins when the phone comes to the foreground, because
/// that is the only moment activation is permitted. So the seconds between the
/// wrist tap and the first captured audio are however long the user takes to
/// notice and tap — which is honest, and is why the notification says "start"
/// rather than implying anything is already running.
@MainActor
final class StartRequestNotification: NSObject, UNUserNotificationCenterDelegate {

    static let shared = StartRequestNotification()

    private let log = Logger(subsystem: "com.scribe.mobile", category: "StartRequest")
    // Nonisolated because the delegate callback that reads them is: identifiers
    // are constants, and the alternative is hopping to the main actor just to
    // compare two strings.
    private nonisolated static let categoryID = "scribe.startRequest"
    private nonisolated static let actionID = "scribe.startRequest.start"
    private nonisolated static let requestID = "scribe.startRequest.pending"

    /// Set when the user taps the notification, consumed when the app is next
    /// active. Two steps rather than one because the tap is delivered while the
    /// app may still be in the background, and starting there would fail for
    /// exactly the reason the notification exists.
    private var startWhenActive = false
    private var observingActivation = false

    private override init() { super.init() }

    // MARK: - Setup

    /// Registers the category and asks for permission, once, in the foreground.
    ///
    /// Only asked of users who actually have the watch app installed. A
    /// notification prompt on first launch, for a feature the user may never
    /// touch, is the kind of thing that gets permission denied out of reflex —
    /// and this permission is worth having at the moment it is needed.
    ///
    /// Must run in the foreground: `requestAuthorization` from a background wake
    /// cannot present anything and resolves to a denial that then sticks.
    func prepareIfWatchAppInstalled() {
        guard UIApplication.shared.applicationState == .active else { return }
        guard WCSession.isSupported(), WCSession.default.isWatchAppInstalled else { return }

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let action = UNNotificationAction(
            identifier: Self.actionID,
            title: "Start Recording",
            options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.categoryID,
                                   actions: [action],
                                   intentIdentifiers: [],
                                   options: [])
        ])
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            Task { @MainActor [weak self] in
                if let error {
                    self?.log.error("""
                        notification authorisation failed: \
                        \(error.localizedDescription, privacy: .public)
                        """)
                } else {
                    self?.log.info("notification authorisation granted=\(granted)")
                }
            }
        }
    }

    // MARK: - Posting

    /// Posts the one-tap start, if there is permission for it.
    ///
    /// Silent when permission was refused. The watch has already told the user
    /// what to do in that case — the notification is a shortcut, not the only
    /// route — so a refused permission degrades the feature rather than breaking
    /// it, and nagging about it on the phone they are not holding would be
    /// pointless.
    func postUnfulfilledStart() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            guard settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = "Scribe could not start from your watch"
            content.body = "iOS will not let Scribe switch the microphone on while "
                         + "it is closed. Tap to open Scribe and start recording."
            content.sound = .default
            content.categoryIdentifier = Self.categoryID
            // Replaces rather than stacks: three taps on the wrist should leave
            // one notification, because they were all the same request.
            let request = UNNotificationRequest(identifier: Self.requestID,
                                                content: content,
                                                trigger: nil)
            center.add(request) { error in
                Task { @MainActor [weak self] in
                    if let error {
                        self?.log.error("""
                            could not post the start notification: \
                            \(error.localizedDescription, privacy: .public)
                            """)
                    } else {
                        self?.log.info("posted the unfulfilled-start notification")
                    }
                }
            }
        }
    }

    // MARK: - Responding

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.notification.request.identifier == Self.requestID else { return }
        let dismissed = response.actionIdentifier == UNNotificationDismissActionIdentifier
        await MainActor.run {
            guard !dismissed else {
                self.log.info("start notification dismissed, not starting")
                return
            }
            self.startWhenActive = true
            self.observeActivation()
            // Try immediately as well. If the tap brought the app all the way to
            // active before this ran, there is no activation notification left
            // to wait for and waiting would hang the request forever.
            self.startIfActive()
        }
    }

    private func observeActivation() {
        guard !observingActivation else { return }
        observingActivation = true
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.startIfActive() }
            }
    }

    private func startIfActive() {
        guard startWhenActive else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        startWhenActive = false
        let engine = AppObjects.engine
        guard engine.state.canStart else {
            log.info("""
                notification tap arrived with the recorder already \
                \(engine.state.rawValue, privacy: .public)
                """)
            return
        }
        log.info("starting from the notification tap, now that the app is active")
        engine.start()
    }
}
