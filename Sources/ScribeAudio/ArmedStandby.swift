#if os(iOS)
import Foundation
import AVFoundation
import ScribeCore
import UserNotifications
import os

/// Armed standby: holding the microphone open on the phone so a start from the
/// watch can succeed.
///
/// ## Why this exists
///
/// iOS will not let a backgrounded app switch the microphone on. That was
/// verified on the device rather than inferred: with the app backgrounded,
/// `AVAudioSession.setActive(true)` fails for a `.record` category, and where
/// activation does succeed for `.playAndRecord` the subsequent
/// `AVAudioEngine.start()` fails instead. `UIBackgroundModes: [audio]` does not
/// change this. It permits *continuing* capture that is already running, which
/// is the entire opening this mode goes through.
///
/// So the user arms the mode in the foreground, where activation is allowed, and
/// the pipeline stays up. A later start from the wrist is then not an activation
/// at all — it redirects the frame handler of a capture that is already running,
/// and a handler swap cannot be refused on the grounds of where the app is.
///
/// ## What makes it reliable
///
/// The capture is started exactly once, when arming, and stopped exactly once,
/// when disarming. Starting and stopping a recording in between only moves the
/// handler. Nothing in the start, stop or start-again cycle touches the audio
/// session, so nothing in that cycle can fail the way a cold start fails. In
/// particular `stop()` must not deactivate the session and `teardownCapture()`
/// must not stop the capture while this mode is armed — both are handled at
/// their call sites, and both would silently reintroduce the cold-start problem
/// on the second recording of a session.
///
/// ## What it costs
///
/// The microphone is held for as long as the mode is armed. That means the
/// orange indicator stays lit and the radio and audio hardware stay awake, and
/// the user is told so at the moment they arm it rather than in a settings
/// screen they will not read. `armedStandbyIdleTimeout` bounds the mistake of
/// leaving it on.
/// A nonisolated mirror of `RecordingEngine.isArmed`.
///
/// Exists for one caller that genuinely cannot reach the main actor:
/// `AppIntent.openAppWhenRun`. That is a *static* property the system reads,
/// on an unspecified thread, before deciding how to run an intent — so it cannot
/// await anything and cannot assume main-actor isolation.
///
/// What it decides is worth the indirection. `openAppWhenRun` tells Siri to
/// foreground the app, which iOS only does for an unlocked device. When standby
/// is holding the session there is nothing to activate, so demanding the
/// foreground would refuse the one case that works from a locked pocket. Reading
/// this lets the intent ask for the foreground only when it actually needs it.
///
/// Both ways of being wrong are safe, which is why a mirror is acceptable at all.
/// Reading false while armed merely opens the app — irritating, not broken.
/// Reading true after standby has died means the intent runs in the background
/// and the start fails, and the intent already proves audio before claiming
/// success, so that surfaces as an honest failure rather than a silent one.
public enum ArmedStandbyFlag {
    private static let state = OSAllocatedUnfairLock(initialState: false)
    public static var isArmed: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

extension RecordingEngine {

    /// Whether arming can be attempted at all. False once armed, and false
    /// while a recording is running, because a running recording already holds
    /// the microphone and arming would fight it for the input node.
    public var canArm: Bool { !isArmed && state == .idle }

    /// How long standby has left before it disarms itself, or nil when not
    /// armed. Recording suspends the countdown: the point of the timeout is to
    /// catch a microphone nobody is using.
    public var armedIdleRemaining: TimeInterval? {
        guard isArmed, state == .idle, let armedSince else { return nil }
        let timeout = settings.armedStandbyIdleTimeout
        guard timeout > 0 else { return nil }
        return max(0, timeout - Date().timeIntervalSince(armedSince))
    }

    /// The level the standby microphone is seeing, 0...1.
    ///
    /// Worth showing, because "armed" is otherwise a claim the user has no way
    /// to check. A meter that moves when they speak is proof the mode is real;
    /// a flat meter means something took the input away and they should know.
    public var armedLevel: Float { armedRMS.withLock { $0 } }

    // MARK: - Arming

    /// Opens the audio session and starts capturing, discarding every frame.
    ///
    /// Must be called with the app in the foreground. Refusing rather than
    /// trying from the background is deliberate: a failed activation leaves the
    /// mode looking armed when it is not, which is the one outcome this whole
    /// design exists to avoid.
    public func arm() {
        guard canArm else { return }

        guard settings.micEnabled else {
            lastError = "Armed standby needs the microphone turned on."
            return
        }
        guard Permissions.microphoneStatus() == .granted else {
            lastError = "Armed standby needs microphone access. Grant it in "
                      + "Settings > Privacy & Security > Microphone."
            return
        }
        // A mode whose purpose is to make a later recording possible should not
        // arm onto a disk that cannot hold one.
        diskGuard.refresh()
        if diskGuard.level == .critical {
            lastError = "Not enough disk space to arm standby "
                      + "(\(diskGuard.formattedAvailable) free)."
            return
        }

        let capture = MicCapture()
        do {
            try capture.start(deviceUID: settings.preferredMicDeviceUID) { [armedRMS] samples, frames, _ in
                // Deliberately the only thing done with standby audio: measure
                // it and drop it. Nothing is buffered and nothing reaches the
                // disk or the transcriber, so arming cannot accumulate a
                // recording the user did not ask for.
                guard frames > 0 else { return }
                var sum: Float = 0
                for i in 0..<frames { sum += samples[i] * samples[i] }
                let rms = (sum / Float(frames)).squareRoot()
                armedRMS.withLock { $0 = max(min(1, rms * 3), $0 * 0.75) }
            }
        } catch {
            armedRMS.withLock { $0 = 0 }
            lastError = "Could not arm standby: \(error.localizedDescription)"
            log.error("arm failed: \(error.localizedDescription, privacy: .public)")
            return
        }

        armedCapture = capture
        isArmed = true
        ArmedStandbyFlag.isArmed = true
        armedSince = Date()
        armedEndedReason = nil
        lastError = nil
        statusMessage = nil
        scheduleArmedIdleDisarm()
        startArmedTicker()
        log.info("armed standby: microphone held open, nothing being written")
    }

    /// Releases the microphone. One call, safe from anywhere, and the only way
    /// the orange indicator goes out.
    public func disarm(reason: String? = nil) {
        guard isArmed else { return }
        isArmed = false
        ArmedStandbyFlag.isArmed = false
        armedSince = nil
        armedEndedReason = reason
        cancelArmedIdleDisarm()
        stopArmedTicker()
        armedRMS.withLock { $0 = 0 }

        armedCapture?.stop()
        armedCapture = nil

        // Only hand the session back if nothing is using it. Disarming during a
        // recording is legitimate — it means "stop holding the microphone once
        // this recording ends" — and deactivating here would kill the recording
        // the user is in the middle of.
        if state == .idle {
            micLevel = 0
            AudioSessionController.deactivate()
        }
        if let reason {
            statusMessage = reason
            log.info("standby disarmed: \(reason, privacy: .public)")
        } else {
            log.info("standby disarmed by the user")
        }
    }

    // MARK: - Handover

    /// Hands the running standby capture to a recording that is starting.
    ///
    /// Returns the capture on success, having pointed it at `handler`, or nil if
    /// there is nothing armed to adopt — in which case the caller starts a
    /// capture the ordinary way and takes the ordinary chance of being refused.
    func adoptArmedCapture(handler: @escaping MicCapture.FrameHandler) -> MicCapture? {
        guard isArmed, let capture = armedCapture else { return nil }
        guard capture.redirect(to: handler) else {
            // Armed but the capture is not running, so standby has been broken
            // by something — a route change, a reset — without us hearing about
            // it. Say so and let the caller cold-start, which may well fail;
            // claiming to still be armed would be worse.
            log.error("armed capture was not running at handover")
            disarm(reason: "Standby stopped working, so the microphone was released.")
            return nil
        }
        armedCapture = nil
        cancelArmedIdleDisarm()
        stopArmedTicker()
        log.info("recording adopted the armed capture: no session activation needed")
        return capture
    }

    /// Takes the capture back when a recording ends, so the next start from the
    /// wrist is still a handler swap rather than a cold start.
    ///
    /// Called instead of stopping the capture. Returns true if standby kept it,
    /// meaning the caller must not stop it and must not deactivate the session.
    func reclaimArmedCapture(_ capture: MicCapture?) -> Bool {
        guard isArmed, let capture else { return false }
        guard capture.redirect(to: { [armedRMS] samples, frames, _ in
            guard frames > 0 else { return }
            var sum: Float = 0
            for i in 0..<frames { sum += samples[i] * samples[i] }
            let rms = (sum / Float(frames)).squareRoot()
            armedRMS.withLock { $0 = max(min(1, rms * 3), $0 * 0.75) }
        }) else {
            disarm(reason: "Standby stopped working, so the microphone was released.")
            return false
        }
        armedCapture = capture
        armedSince = Date()
        scheduleArmedIdleDisarm()
        startArmedTicker()
        log.info("standby reclaimed the capture after the recording ended")
        return true
    }

    // MARK: - Idle disarm

    func scheduleArmedIdleDisarm() {
        cancelArmedIdleDisarm()
        let timeout = settings.armedStandbyIdleTimeout
        // Zero is "never", and the reminders below are what stands in for the
        // disarm that is not going to happen.
        guard timeout > 0 else {
            ArmedStandbyReminder.schedule()
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isArmed, self.state == .idle else { return }
                self.disarm(reason: "Standby turned itself off after "
                          + ArmedStandbyTimeout.label(timeout)
                          + " with nothing recorded, to stop holding the microphone.")
            }
        }
        timer.resume()
        armedIdleTimer = timer
    }

    func cancelArmedIdleDisarm() {
        armedIdleTimer?.cancel()
        armedIdleTimer = nil
        ArmedStandbyReminder.cancel()
    }

    // MARK: - Standby meter

    /// Publishes the standby level onto `micLevel` so existing meters work.
    ///
    /// Only runs while armed and idle. During a recording the real ticker owns
    /// `micLevel` and this one is stopped, so the two never fight over it.
    func startArmedTicker() {
        stopArmedTicker()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isArmed, self.state == .idle else { return }
                self.micLevel = self.armedRMS.withLock { $0 }
                self.micCallbacks = self.armedCapture?.callbackCount ?? 0
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        armedTicker = timer
    }

    func stopArmedTicker() {
        armedTicker?.invalidate()
        armedTicker = nil
    }
}

/// The backstop for a standby session that has no automatic turn-off.
///
/// The idle disarm exists so a forgotten standby does not run the microphone
/// all day. Choosing "Never" removes it, and removing a safeguard is only
/// honest if something else notices — so the one choice that switches the
/// timeout off schedules these instead. They are the whole of the difference
/// between "stays on until you turn it off" and "stays on until the battery
/// goes", and they cost two pending notification requests.
///
/// Nothing is requested here. Notification permission is asked for by the phone
/// app, of watch users, at the moment the watch feature needs it, and standby
/// is only offered to those same users. A refused permission degrades this to
/// nothing, which is the same bargain `StartRequestNotification` makes.
public enum ArmedStandbyReminder {

    /// Two hours, then eight. The first catches the meeting that ended without
    /// anyone touching the phone; the second catches the day that got away.
    /// Not repeating: a repeat would keep firing after the app that scheduled
    /// it had been force-quit, and by then the microphone is long since closed
    /// and the notification is a lie.
    private static let delays: [TimeInterval] = [2 * 60 * 60, 8 * 60 * 60]
    private static let prefix = "scribe.standby.stillOn."
    private static let log = Logger(subsystem: "com.scribe.mobile", category: "Standby")

    private static var identifiers: [String] { delays.indices.map { "\(prefix)\($0)" } }

    /// Whether the reminders are still wanted by the time the permission check
    /// comes back. Standby can be armed and disarmed inside a second — a watch
    /// tap arriving while the user is still on the card does exactly that — and
    /// without this the cancellation would run before the asynchronous add and
    /// leave two reminders queued against a microphone that is already closed.
    private static let wanted = OSAllocatedUnfairLock(initialState: false)

    /// Queues the reminders. Replaces any already pending, so re-arming after a
    /// recording restarts the clock rather than stacking a second set.
    public static func schedule() {
        wanted.withLock { $0 = true }
        let opening = UNUserNotificationCenter.current()
        opening.removePendingNotificationRequests(withIdentifiers: identifiers)
        opening.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional else { return }
            guard wanted.withLock({ $0 }) else { return }
            // Fetched again rather than captured: the centre is not `Sendable`
            // and this closure is.
            let center = UNUserNotificationCenter.current()
            for (index, delay) in delays.enumerated() {
                let content = UNMutableNotificationContent()
                content.title = "Scribe Standby is still on"
                content.body = "The microphone has been open for "
                             + ArmedStandbyTimeout.label(delay)
                             + " with nothing recorded. You chose no automatic "
                             + "turn-off, so it stays on until you turn it off. "
                             + "Tap to open Scribe."
                content.sound = .default
                center.add(UNNotificationRequest(
                    identifier: "\(prefix)\(index)",
                    content: content,
                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay,
                                                               repeats: false)))
            }
            log.info("queued the forgotten-standby reminders")
        }
    }

    /// Drops them. Called from `cancelArmedIdleDisarm`, which every path out of
    /// standby already goes through — disarming, a recording adopting the
    /// capture, and re-arming — so no path can leave one behind.
    ///
    /// Also called by the app when it becomes active and finds nothing armed,
    /// which is the one case the engine cannot cover: a process force-quit
    /// while armed takes the microphone with it and leaves the reminders.
    public static func cancel() {
        wanted.withLock { $0 = false }
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}
#endif
