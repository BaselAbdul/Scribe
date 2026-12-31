import AppIntents
import Foundation
import ScribeAudio
import ScribeCore
import UIKit

/// Siri and Shortcuts entry points.
///
/// These exist to answer a specific question: can a spoken command reach the
/// phone's recorder without the user touching the phone? The watch remote runs
/// into a hard restriction — iOS will not let a backgrounded app switch the
/// microphone on — and armed standby works around it by holding the microphone
/// open in advance. Siri would be the other route, if it can foreground the app
/// and start a recording on request.
///
/// `openAppWhenRun` is the mechanism, and it is also the limitation. It brings
/// Scribe to the foreground, which is exactly what makes activation legal, and
/// foregrounding an app is something iOS only does for an unlocked device. So
/// this cannot beat the security boundary the watch remote already ran into; the
/// most it can do is collapse "unlock, find Scribe, open, tap record" into a
/// sentence. Whether Siri *on the watch* will relay such a command to the phone
/// at all is the part worth measuring rather than assuming, which is what these
/// are installed to find out.
///
/// Stopping is the interesting asymmetry, and it is why `StopRecordingIntent`
/// deliberately does not open the app. A running recording already holds the
/// session, so stopping needs no foreground and no activation — the same reason
/// the watch's Stop button is reliable while its Record button is not.

// MARK: - Start

struct StartRecordingIntent: AppIntent, ForegroundContinuableIntent {

    static let title: LocalizedStringResource = "Start Recording"

    // A single literal, not a concatenation: the AppIntents metadata processor
    // extracts these at build time and rejects anything it cannot read statically.
    static let description = IntentDescription("""
        Starts recording in Scribe. With Watch Standby on, recording begins \
        straight away even if your iPhone is locked. Without it, iOS requires \
        Scribe to be open before it will switch the microphone on, so you will \
        be asked to unlock.
        """)

    /// False, and the app is brought forward from inside `perform()` instead —
    /// but only when it is actually needed.
    ///
    /// `openAppWhenRun` looked like the right switch and cannot be used for this:
    /// the AppIntents metadata processor rejects a computed value outright with
    /// "must be static, have a compile-time constant value", failing the whole
    /// target. So the decision cannot be made at build time, which is correct in
    /// hindsight, because it depends on something only knowable at the moment the
    /// user speaks.
    ///
    /// Why it has to be conditional: opening the app is what makes session
    /// activation legal, and without it a cold start fails — measured on device.
    /// But iOS only foregrounds an app for an *unlocked* device, so demanding it
    /// unconditionally means voice start can never work from a locked pocket,
    /// which is the case actually worth having. Armed standby removes the need
    /// entirely: the session is already held, so starting is a handler swap that
    /// no lock screen has any reason to refuse.
    ///
    /// `ForegroundContinuableIntent` is the supported way to ask mid-perform, so
    /// the unlock prompt appears only for the users who genuinely need one.
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let engine = AppObjects.engine

        if engine.state == .recording {
            return .result(dialog: "Scribe is already recording.")
        }
        if engine.state == .paused {
            engine.resume()
            return .result(dialog: "Carrying on with the recording.")
        }
        guard engine.state.canStart else {
            return .result(dialog: "Scribe is still saving the last recording.")
        }

        // The whole point of the conditional. Armed means the microphone is
        // already open, so the recording can begin exactly here, with the phone
        // locked and in a pocket and no prompt of any kind. Unarmed means there
        // is a session to activate, which iOS refuses to a background app, so the
        // app has to come forward first — and on a locked phone that is where the
        // user is asked to unlock, which is the honest place for it.
        if !ArmedStandbyFlag.isArmed {
            try await requestToContinueInForeground()
        }

        let earlier = engine.micCallbacks
        engine.start()
        let baseline = min(earlier, engine.micCallbacks)

        // The same proof the watch requires, for the same reason: a recorder can
        // report `.recording` and capture nothing, and Siri saying "recording"
        // over a silent file would be the exact failure this app is built to
        // avoid. Buffers arrive every few milliseconds once the graph is live.
        let started = await waitUntil(seconds: 4) {
            engine.state != .idle || engine.lastError != nil
        }
        guard started, engine.state != .idle else {
            return .result(dialog: IntentDialog(
                stringLiteral: engine.lastError ?? "Scribe could not start recording."))
        }
        let flowing = await waitUntil(seconds: 2) { engine.micCallbacks > baseline }
        guard flowing else {
            return .result(dialog: IntentDialog(stringLiteral:
                "Scribe says it is recording but no audio is coming through. "
                + "Check it on screen."))
        }
        return .result(dialog: "Recording.")
    }

    private func waitUntil(seconds: Int, _ condition: @MainActor () -> Bool) async -> Bool {
        if await MainActor.run(body: condition) { return true }
        for _ in 0..<(seconds * 20) {
            try? await Task.sleep(for: .milliseconds(50))
            if await MainActor.run(body: condition) { return true }
        }
        return await MainActor.run(body: condition)
    }
}

// MARK: - Stop

struct StopRecordingIntent: AppIntent {

    static let title: LocalizedStringResource = "Stop Recording"

    static let description = IntentDescription(
        "Stops the recording Scribe is making and saves it.")

    /// Deliberately absent, unlike the start intent. A running recording already
    /// holds an active session, so stopping it needs neither the foreground nor
    /// an activation — and opening the app to do it would drag the user's screen
    /// away from whatever they were doing for no reason.
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let engine = AppObjects.engine
        guard engine.state.canStop else {
            return .result(dialog: "Scribe is not recording.")
        }
        let elapsed = engine.mediaElapsed
        engine.stop()
        return .result(dialog: IntentDialog(
            stringLiteral: "Stopped after \(formatDuration(elapsed)). Saving it now."))
    }
}

// MARK: - Standby

struct ArmStandbyIntent: AppIntent {

    static let title: LocalizedStringResource = "Turn On Watch Standby"

    static let description = IntentDescription("""
        Holds the microphone open so your Apple Watch can start a recording \
        instantly. Uses extra battery and keeps the orange microphone indicator \
        lit until it is turned off.
        """)

    /// Arming *is* an audio-session activation, so it has the same foreground
    /// requirement a start does. Opening the app is not a nicety here; without
    /// it the arm would be refused.
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let engine = AppObjects.engine
        if engine.isArmed {
            return .result(dialog: "Standby is already on.")
        }
        guard engine.canArm else {
            return .result(dialog: "Standby needs the recording to be stopped first.")
        }
        engine.arm()
        guard engine.isArmed else {
            return .result(dialog: IntentDialog(
                stringLiteral: engine.lastError ?? "Scribe could not turn standby on."))
        }
        return .result(dialog: IntentDialog(stringLiteral:
            "Standby on. Your watch can start a recording now. The microphone "
            + "stays open until you turn it off."))
    }
}

struct DisarmStandbyIntent: AppIntent {

    static let title: LocalizedStringResource = "Turn Off Watch Standby"

    static let description = IntentDescription(
        "Releases the microphone that Watch Standby is holding open.")

    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let engine = AppObjects.engine
        guard engine.isArmed else {
            return .result(dialog: "Standby is already off.")
        }
        engine.disarm(reason: "Standby turned off with Siri.")
        return .result(dialog: "Standby off. The microphone is released.")
    }
}

// MARK: - Phrases

/// The spoken phrases, registered automatically when the app is installed.
///
/// `\(.applicationName)` is required in every phrase — App Shortcuts must name
/// the app, so Siri can never be ambiguous about which recorder it is talking to.
struct ScribeAppShortcuts: AppShortcutsProvider {

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartRecordingIntent(),
            // Several wordings, because the failure mode here is a user saying
            // something reasonable and being told no. Every phrase must contain
            // the app-name token, and that token resolves against
            // INAlternativeAppNames as well as the real name — so the three
            // alternatives registered in Info.plist widen all of these at once
            // rather than each needing its own misheard variant.
            phrases: [
                "Start recording with \(.applicationName)",
                "Start a recording in \(.applicationName)",
                "Start a meeting recording in \(.applicationName)",
                "Record a meeting with \(.applicationName)",
                "Record with \(.applicationName)",
                "New recording in \(.applicationName)",
                "Take a recording with \(.applicationName)",
            ],
            shortTitle: "Start Recording",
            systemImageName: "mic.fill")

        AppShortcut(
            intent: StopRecordingIntent(),
            phrases: [
                "Stop recording with \(.applicationName)",
                "Stop the recording in \(.applicationName)",
                "Stop \(.applicationName)",
            ],
            shortTitle: "Stop Recording",
            systemImageName: "stop.fill")

        AppShortcut(
            intent: ArmStandbyIntent(),
            phrases: [
                "Turn on standby in \(.applicationName)",
                "Arm \(.applicationName)",
            ],
            shortTitle: "Standby On",
            systemImageName: "applewatch.radiowaves.left.and.right")

        AppShortcut(
            intent: DisarmStandbyIntent(),
            phrases: [
                "Turn off standby in \(.applicationName)",
                "Disarm \(.applicationName)",
            ],
            shortTitle: "Standby Off",
            systemImageName: "applewatch.slash")
    }
}
