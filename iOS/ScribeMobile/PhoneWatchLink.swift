import Foundation
import ScribeAudio
import ScribeCore
import UIKit
import WatchConnectivity
import os

/// The phone's end of the watch remote.
///
/// Turns the five commands in `WatchLink` into calls on the one
/// `RecordingEngine`, and — the part that matters — turns the *result* into
/// something the wrist can trust. Every reply carries both an outcome and a
/// fresh snapshot, so the watch never has to infer what happened from the fact
/// that a message came back.
///
/// The confirmation is deliberately not "the engine's state variable changed".
/// A recorder can enter `.recording` and capture nothing: on iOS that is what a
/// refused audio-session activation looks like from the outside, and it is the
/// specific failure this app is most exposed to, because a command from the
/// watch usually arrives while the phone is suspended in a pocket. So a start
/// or a resume is only reported as applied once microphone buffers have actually
/// been counted. Until then it is `couldNotConfirmAudio`, which the watch draws
/// as a failure.
@MainActor
final class PhoneWatchLink: NSObject, WCSessionDelegate {

    static let shared = PhoneWatchLink()

    private let log = Logger(subsystem: "com.scribe.mobile", category: "WatchLink")

    /// Resolved on `start()` rather than injected, because the earliest caller
    /// is `ScribeMobileApp.init` and the whole point of `AppObjects` is that
    /// neither side has to be constructed before the other.
    private var engine: RecordingEngine?
    private var hasStarted = false
    private var stateObservationArmed = false

    /// The last context pushed, so an unchanged state does not spend a
    /// transfer. `updateApplicationContext` replaces rather than queues, but the
    /// budget is still finite and the engine's ticker changes `mediaElapsed`
    /// ten times a second — pushing on every one of those would be a message
    /// storm carrying nothing the watch cannot work out for itself.
    /// Armed is part of the key, not just the recording state. Arming and
    /// disarming both leave the recorder idle, so keying on state alone would
    /// suppress exactly the pushes that change what the watch's Start button
    /// means.
    private var lastPushedState: WatchLink.Snapshot.State?
    private var lastPushedArmed: Bool?

    /// Whether the watch app actually reached the watch.
    ///
    /// Not the same as a watch being paired: a paired watch with no Scribe on it
    /// has nothing to remote-control the phone with, so the phone should not
    /// offer a mode whose only purpose is serving that remote.
    var isWatchAppInstalled: Bool {
        WCSession.isSupported() && WCSession.default.isWatchAppInstalled
    }

    private override init() { super.init() }

    // MARK: - Lifecycle

    /// Activates the session and starts watching the engine.
    ///
    /// Called from `ScribeMobileApp.init`, which is the earliest point in the
    /// process that exists on *every* launch — foreground, background wake for
    /// a watch message, or relaunch after a jetsam kill. Setting the delegate
    /// later, from a view's `.task`, would have worked for every case except
    /// the one this feature is built for.
    func start() {
        guard !hasStarted else { return }
        guard WCSession.isSupported() else {
            log.info("WatchConnectivity is not supported on this device")
            return
        }
        hasStarted = true
        engine = AppObjects.engine
        let session = WCSession.default
        session.delegate = self
        session.activate()
        log.info("activating the watch session")
        // Recorded first, so that the journal's process-start clock is set
        // before any message can be handled. The gap between this line and the
        // next one is what distinguishes a command that woke the app from one
        // handled by an app that was already running.
        WatchCommandJournal.record("launch: phase=\(WatchCommandJournal.phase())")

        // Notification permission can only be asked for in the foreground, and
        // `isWatchAppInstalled` is only meaningful once the session has
        // activated. Neither condition is reliably true here — this runs on
        // background wakes too — so it is retried on every activation rather
        // than asked once, where a background launch would waste the attempt.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main) { _ in
                MainActor.assumeIsolated {
                    StartRequestNotification.shared.prepareIfWatchAppInstalled()
                    // The forgotten-standby reminders belong to a live armed
                    // session, and the engine drops them on every path out of
                    // one. The path it cannot see is this process being
                    // force-quit while armed: that closes the microphone and
                    // leaves the reminders queued to say otherwise. Nothing
                    // armed and reminders pending can only mean that, so they
                    // go here.
                    if AppObjects.engine.isArmed == false {
                        ArmedStandbyReminder.cancel()
                    }
                }
            }
    }

    // MARK: - Snapshots

    private func snapshot() -> WatchLink.Snapshot {
        guard let engine else { return .unknownIdle }
        let wireState: WatchLink.Snapshot.State =
            switch engine.state {
            case .idle: .idle
            case .recording: .recording
            case .paused: .paused
            case .stopping: .stopping
            }
        return WatchLink.Snapshot(
            state: wireState,
            mediaElapsed: engine.mediaElapsed,
            pausedDuration: engine.pausedDuration,
            micCallbacks: engine.micCallbacks,
            micLevel: engine.micLevel,
            awaitingManualResume: engine.awaitingManualResume,
            lastError: engine.lastError,
            statusMessage: engine.statusMessage,
            capturedAt: Date(),
            phoneWasForeground: UIApplication.shared.applicationState == .active,
            armed: WatchLink.Snapshot.Armed(
                isArmed: engine.isArmed,
                idleRemaining: engine.armedIdleRemaining,
                level: engine.armedLevel))
    }

    /// Pushes the current state as the application context.
    ///
    /// `updateApplicationContext` and not `sendMessage`, because this is state
    /// rather than a command: it has no reply, it is worthless if superseded,
    /// and it has to survive the watch being asleep. The system holds exactly
    /// the latest one and hands it over when the watch app next runs, which is
    /// the correct semantics for "what is the recorder doing" and the wrong ones
    /// for "start recording".
    func pushContext(force: Bool = false) {
        guard hasStarted, WCSession.default.activationState == .activated else { return }
        let current = snapshot()
        if !force, current.state == lastPushedState, current.isArmed == lastPushedArmed {
            return
        }
        lastPushedState = current.state
        lastPushedArmed = current.isArmed
        do {
            try WCSession.default.updateApplicationContext(WatchLink.encode(current))
            log.info("pushed context: \(current.state.rawValue, privacy: .public)")
        } catch {
            // Not surfaced to the user. A failed context push means the watch's
            // *passive* display may be stale, which the watch itself already
            // handles by asking on appear; it says nothing about whether a
            // command would work, so raising it in the phone's UI would be
            // noise about a screen the user is not looking at.
            log.error("context push failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Re-arms a one-shot observation of the engine's recording state.
    ///
    /// `withObservationTracking` fires once and then forgets, so it is re-armed
    /// from inside its own change handler. Only `state` and the manual-resume
    /// flag are read, which is what keeps this from firing on every tick of the
    /// elapsed-time counter — the tracking closure observes exactly the
    /// properties it touches, so touching fewer is the whole mechanism.
    private func trackEngineState() {
        guard let engine else { return }
        stateObservationArmed = true
        withObservationTracking {
            _ = engine.state
            _ = engine.awaitingManualResume
            // Armed is state the watch draws a button from, so a change to it has
            // to reach the wrist unprompted. Without this, disarming on the phone
            // would leave the watch offering a Start that has quietly gone back
            // to being impossible until the next time it asked.
            _ = engine.isArmed
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pushContext()
                self.trackEngineState()
            }
        }
    }

    // MARK: - Commands

    /// How long to wait for the recorder to leave `idle` after a start.
    ///
    /// Generous because `start()` is not always synchronous: a first-ever run
    /// puts a microphone prompt in the way, and building the capture graph on a
    /// cold process includes an `AVAudioEngine` start.
    private static let startSettleTimeout: Duration = .seconds(4)

    /// How long to wait for the first microphone buffer once the recorder says
    /// it is recording. Buffers arrive roughly every 10 ms once the graph is
    /// live, so anything approaching this means they are not coming at all.
    private static let audioProofTimeout: Duration = .seconds(2)

    /// How long to wait for a stop to finish writing the file.
    ///
    /// A stop has a container stitch to do, and its duration scales with the
    /// length of the recording. When this runs out the reply says `stopping`
    /// rather than lying in either direction: the recording *is* being saved,
    /// and the watch says so.
    private static let stopSettleTimeout: Duration = .seconds(8)

    private func handle(_ request: WatchLink.Request) async -> WatchLink.Reply {
        guard let engine else {
            return WatchLink.Reply(
                outcome: .refused("Scribe on the phone is not ready."),
                snapshot: .unknownIdle)
        }
        WatchCommandJournal.record("""
            \(request.command.rawValue): received phase=\(WatchCommandJournal.phase()) \
            state=\(engine.state.rawValue) micCallbacks=\(engine.micCallbacks)
            """)

        switch request.command {
        case .refresh:
            return WatchLink.Reply(outcome: .applied, snapshot: snapshot())

        case .start:
            return await start(engine)

        case .pause:
            guard engine.state.canPause else {
                return notApplicable(engine, "Nothing is recording.")
            }
            engine.pause()
            // Pause is a local bookkeeping change — the audio graph stays up on
            // purpose so that resuming is instant — so there is nothing to wait
            // for and nothing to prove beyond the state itself.
            guard engine.state == .paused else {
                return WatchLink.Reply(
                    outcome: .refused(engine.lastError ?? "The phone would not pause."),
                    snapshot: snapshot())
            }
            return WatchLink.Reply(outcome: .applied, snapshot: snapshot())

        case .resume:
            guard engine.state.canResume else {
                return notApplicable(engine, "Nothing is paused.")
            }
            let earlier = engine.micCallbacks
            engine.resume()
            let baseline = min(earlier, engine.micCallbacks)
            guard engine.state == .recording else {
                return WatchLink.Reply(
                    outcome: .refused(engine.lastError ?? "The phone would not resume."),
                    snapshot: snapshot())
            }
            // Resuming after an interruption rebuilds the microphone engine, so
            // this can fail for exactly the same reasons a start can, and gets
            // exactly the same proof.
            return await confirmingAudio(engine, above: baseline,
                                         verb: "resume the recording")

        case .stop:
            guard engine.state.canStop else {
                return notApplicable(engine, "Nothing is recording.")
            }
            engine.stop()
            let settled = await waitUntil(deadline: Self.stopSettleTimeout) {
                engine.state == .idle
            }
            if !settled {
                log.info("stop is still finalising after the timeout")
            }
            return WatchLink.Reply(outcome: .applied, snapshot: snapshot())

        case .disarm:
            guard engine.isArmed else {
                return notApplicable(engine, "Standby is already off.")
            }
            // No proof step and no waiting. Releasing hardware is synchronous and
            // iOS never refuses it, which is the asymmetry that makes disarm a
            // command the watch can offer and arm one it cannot.
            engine.disarm(reason: "Standby turned off from your watch.")
            guard !engine.isArmed else {
                return WatchLink.Reply(
                    outcome: .refused("The phone would not release the microphone."),
                    snapshot: snapshot())
            }
            return WatchLink.Reply(outcome: .applied, snapshot: snapshot())
        }
    }

    private func start(_ engine: RecordingEngine) async -> WatchLink.Reply {
        guard engine.state.canStart else {
            return notApplicable(engine, engine.state == .paused
                                 ? "The recording is paused, not stopped."
                                 : "Already recording.")
        }
        // Read before starting, because a failed start is about to be explained
        // and the explanation depends on where the app was when it tried.
        let wasActive = UIApplication.shared.applicationState == .active
        let earlier = engine.micCallbacks
        engine.start()
        let baseline = min(earlier, engine.micCallbacks)

        // The engine reports a refusal by setting `lastError` and staying idle,
        // and it does that synchronously for every reason except the microphone
        // prompt. Polling covers both without having to know which happened.
        let left = await waitUntil(deadline: Self.startSettleTimeout) {
            engine.state != .idle || engine.lastError != nil
        }
        if let error = engine.lastError, engine.state == .idle {
            offerOneTapStart(wasActive: wasActive)
            return WatchLink.Reply(outcome: .refused(Self.explainFailedStart(error, wasActive: wasActive)),
                                   snapshot: snapshot())
        }
        guard left, engine.state != .idle else {
            offerOneTapStart(wasActive: wasActive)
            return WatchLink.Reply(
                outcome: .refused(Self.explainFailedStart(nil, wasActive: wasActive)),
                snapshot: snapshot())
        }
        return await confirmingAudio(engine, above: baseline, verb: "start recording")
    }

    /// Turns a failed start into something the wearer can act on.
    ///
    /// Measured on an iPhone 17 Pro Max on iOS 27: with the app in the background
    /// iOS refuses to activate a recording session at all. A plain
    /// `.record`/`.default` session fails `setActive` outright, and this app's
    /// `.playAndRecord` session activates but then cannot start the engine, which
    /// surfaces as CoreAudio 2003329396 — `'what'`, the framework's catch-all.
    /// Neither string means anything on a wrist, and neither tells the user that
    /// the one thing which *would* work is taking the phone out.
    ///
    /// So the app's own state, not the error text, decides the wording. The error
    /// is unreliable for this — two configurations produced two unrelated failures
    /// for one underlying cause — whereas whether the app was active is exactly
    /// the condition that governs it. The raw text still travels in the snapshot's
    /// `lastError` for the journal; it is just not what the watch leads with.
    private static func explainFailedStart(_ error: String?, wasActive: Bool) -> String {
        guard !wasActive else {
            // Awake and still refused, so this is a real fault and the underlying
            // message is the most useful thing available.
            return error ?? "The phone did not start recording."
        }
        return "Open Scribe on your iPhone to start — iOS will not let it "
            + "switch the microphone on from the background. Turn on Standby "
            + "there to start from your wrist next time."
    }

    /// Posts the one-tap notification, but only for the failure it can actually
    /// help with.
    ///
    /// A start refused while the app was *active* is a genuine fault — a denied
    /// microphone, a full disk — and a notification saying "tap to open Scribe"
    /// would be useless advice to someone already looking at it. The background
    /// case is the one where opening the app is the fix, so it is the only one
    /// that gets a shortcut to doing so.
    private func offerOneTapStart(wasActive: Bool) {
        guard !wasActive else { return }
        StartRequestNotification.shared.postUnfulfilledStart()
    }

    /// Waits for evidence that the microphone is delivering, and reports the
    /// absence of it as a failure.
    ///
    /// `micCallbacks` is the engine's mirror of the capture object's buffer
    /// count, refreshed by its 10 Hz ticker. Reading a mirror rather than the
    /// capture object directly is not a compromise here, it is a second
    /// measurement for free: the ticker is a main-run-loop timer, so a count
    /// that never moves means either no audio or no run loop, and both of those
    /// are reasons the user must not be told a recording is under way.
    private func confirmingAudio(_ engine: RecordingEngine,
                                 above baseline: Int,
                                 verb: String) async -> WatchLink.Reply {
        let flowing = await waitUntil(deadline: Self.audioProofTimeout) {
            engine.micCallbacks > baseline
        }
        guard flowing else {
            let detail = engine.lastError.map { " (\($0))" } ?? ""
            log.error("""
                no microphone buffers within the proof window; \
                state \(engine.state.rawValue, privacy: .public)
                """)
            return WatchLink.Reply(
                outcome: .couldNotConfirmAudio(
                    "The phone says it is recording but no audio is arriving\(detail)."),
                snapshot: snapshot())
        }
        log.info("confirmed audio for \(verb, privacy: .public)")
        return WatchLink.Reply(outcome: .applied, snapshot: snapshot())
    }

    private func notApplicable(_ engine: RecordingEngine, _ reason: String) -> WatchLink.Reply {
        WatchLink.Reply(outcome: .notApplicable(reason), snapshot: snapshot())
    }

    private static func describe(_ outcome: WatchLink.Outcome) -> String {
        switch outcome {
        case .applied: "applied"
        case .refused(let reason): "refused (\(reason))"
        case .notApplicable(let reason): "not applicable (\(reason))"
        case .couldNotConfirmAudio(let reason): "NO AUDIO CONFIRMED (\(reason))"
        }
    }

    /// Polls `condition` until it holds or the deadline passes.
    ///
    /// Polling rather than observing because the things being waited on are
    /// updated by a timer and by callbacks on other threads, and because the
    /// sleep is what lets that timer run at all: this is called from a message
    /// handler on the main actor, so a spin would starve the very ticker whose
    /// output is the answer.
    private func waitUntil(deadline: Duration,
                           _ condition: () -> Bool) async -> Bool {
        if condition() { return true }
        let start = ContinuousClock.now
        while ContinuousClock.now - start < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            if condition() { return true }
        }
        return condition()
    }

    // MARK: - WCSessionDelegate

    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: (any Error)?) {
        let state = activationState.rawValue
        let message = error?.localizedDescription
        // Read here rather than after the actor hop: these are the facts that
        // say whether there is a watch to talk to at all, and the two that are
        // easiest to get wrong are `isPaired` (a watch exists) and
        // `isWatchAppInstalled` (our app reached it). A watch app that never
        // propagated looks exactly like a watch app that is ignoring us.
        let summary = """
            paired=\(session.isPaired) \
            watchAppInstalled=\(session.isWatchAppInstalled) \
            complicationEnabled=\(session.isComplicationEnabled) \
            reachable=\(session.isReachable)
            """
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let message {
                self.log.error("activation failed: \(message, privacy: .public)")
                WatchCommandJournal.record("activation failed: \(message)")
                return
            }
            self.log.info("session activated (state \(state))")
            WatchCommandJournal.record("activated: state=\(state) \(summary)")
            if !self.stateObservationArmed { self.trackEngineState() }
            StartRequestNotification.shared.prepareIfWatchAppInstalled()
            // Forced, because this is the first context of the process and the
            // watch may be holding one from a previous run that said
            // `recording` about a recording this process knows nothing about.
            self.pushContext(force: true)
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// A part of what the watch heard. Dealt with here and now, because the system takes
    /// the file away as soon as this returns.
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let part = file.metadata.flatMap({ ListenWire.unpack(ListenPart.self, ListenWire.part, from: $0) }) else { return }
        WatchArrivals.received(file.fileURL, part)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if let note = ListenWire.unpack(ListenNote.self, ListenWire.note, from: userInfo) { WatchArrivals.received(note) }
    }

    /// Required on iOS, and the reactivation is not boilerplate: this is
    /// delivered when the user switches to a different paired watch, and the
    /// session stays dead until it is activated against the new one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        WCSession.default.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            self?.log.info("watch reachable: \(reachable)")
            // Newly reachable means the watch app has just come to the
            // foreground, and the state it is showing is whatever it had when it
            // was last awake. Pushing now is cheaper than making it ask.
            if reachable { self?.pushContext(force: true) }
        }
    }

    /// A command from the wrist.
    ///
    /// The payload is pulled out here, on the delivering queue, because
    /// `[String: Any]` is not `Sendable` and carrying one onto the main actor is
    /// a data race the compiler is right to reject. The `Data` inside it is a
    /// value and crosses safely; the reply handler cannot be made `Sendable` at
    /// all and is boxed, which is sound because it is called exactly once and
    /// only from the main actor.
    nonisolated func session(_ session: WCSession,
                             didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        let payload = message[WatchLink.payloadKey] as? Data
        let reply = UncheckedSendable(replyHandler)
        Task { @MainActor [weak self] in
            guard let self else {
                reply.value(WatchLink.encode(WatchLink.Reply(
                    outcome: .refused("Scribe on the phone is not running."),
                    snapshot: .unknownIdle)))
                return
            }
            guard let payload,
                  let request = try? WatchLink.decoder.decode(WatchLink.Request.self,
                                                              from: payload) else {
                self.log.error("undecodable message from the watch")
                reply.value(WatchLink.encode(WatchLink.Reply(
                    outcome: .refused("The phone could not read that command."),
                    snapshot: self.snapshot())))
                return
            }

            // A command that arrives while the app is suspended is the normal
            // case, not the exception, and the wake it gets is short. Starting a
            // recording involves activating an audio session and standing up an
            // `AVAudioEngine`, and being suspended halfway through that would
            // leave a half-built recorder and an unanswered reply — which on the
            // wrist is indistinguishable from the phone being out of range.
            // The assertion buys the seconds needed to finish and to answer.
            let assertion = UIApplication.shared.beginBackgroundTask(
                withName: "Scribe watch command")
            let began = Date()
            let result = await self.handle(request)
            WatchCommandJournal.record("""
                \(request.command.rawValue): \(Self.describe(result.outcome)) \
                after \(String(format: "%.2f", Date().timeIntervalSince(began)))s \
                state=\(result.snapshot.state.rawValue) \
                micCallbacks=\(result.snapshot.micCallbacks) \
                micLevel=\(String(format: "%.3f", result.snapshot.micLevel)) \
                error=\(result.snapshot.lastError ?? "none")
                """)
            reply.value(WatchLink.encode(result))
            // Pushed as well as replied. The reply reaches the watch app that
            // asked; the context is what a *complication* reads, and it is the
            // only thing that updates the face.
            self.pushContext(force: true)
            if assertion != .invalid {
                UIApplication.shared.endBackgroundTask(assertion)
            }
        }
    }
}

/// A box that carries a non-`Sendable` value across an isolation boundary.
///
/// Used for exactly one thing — WatchConnectivity's reply handler — and sound
/// for that one thing because the handler is invoked once, on the main actor,
/// and never stored. Named rather than spelled `nonisolated(unsafe)` at the use
/// site so that the reasoning has somewhere to live.
private struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
