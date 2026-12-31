#if DEBUG

import AVFoundation
import Foundation
import ScribeAudio
import ScribeCore
import UIKit

/// Answers one question: can this app *begin* capturing audio while it is in the
/// background?
///
/// That question decides whether a watch remote is worth building. When the user
/// taps start on the wrist the phone is normally in a pocket with the screen off,
/// and iOS is documented to restrict starting audio capture from a background
/// app. `UIBackgroundModes: [audio]` is what lets capture *continue* into the
/// background; whether it also permits *starting* is a different claim, and this
/// app is not entitled to assume the generous reading of it.
///
/// The honest thing would be to test the real path — a `sendMessage` from the
/// watch — and that is what `PhoneWatchLink` is instrumented for. This exists
/// because that path was blocked on the watch itself (Developer Mode was off, so
/// the watch app could not be installed), and the audio half of the question does
/// not actually depend on the watch: `AVAudioSession.setActive` and
/// `AVAudioEngine.start` either work with `applicationState == .background` or
/// they do not, and nothing about how the process came to be running changes that.
///
/// What this therefore proves, and what it does not:
///
///   * Proves: whether audio capture can be started, and produce real samples,
///     with the app in the background rather than the foreground.
///   * Does not prove: that WatchConnectivity delivers a message to a *suspended*
///     app and gives it long enough to do this. That is a separate claim, it is
///     documented behaviour, and `WatchCommandJournal` records the evidence for
///     it — time since process start — the first time a real command arrives.
///
/// Driven by a launch argument, following the same pattern as
/// `-ScribeInitialTab`, because `UserDefaults` reads `-key value` for free and
/// this needs no plumbing through the app:
///
///     xcrun devicectl device process launch --device <udid> com.scribe.mobile \
///         -- -ScribeBackgroundStartAfter 20
///
/// Compiled out of release builds. A shipping recorder should not be able to
/// start itself because of an argument.
@MainActor
enum BackgroundStartProbe {

    /// How long to record before stopping, once started.
    ///
    /// Long enough that the resulting file is unambiguously a recording rather
    /// than an encoder artefact, and short enough not to leave a large session in
    /// the user's list.
    private static let captureSeconds = 8

    /// Doubles as the one-shot guard. `NSNull` is stored for the foreground
    /// control, which has no notification to observe but still must not arm twice.
    private static var observer: NSObjectProtocol?

    /// Separate from `observer` because arming and firing happen in different
    /// app states and both have to be one-shot independently.
    private static var armObserver: NSObjectProtocol?

    /// Waits for the app to actually be in the background, then fires.
    ///
    /// The first version of this counted seconds from launch and took its
    /// background assertion in `ScribeMobileApp.init`, and it never fired once:
    /// an assertion requested before the app has finished launching comes back
    /// invalid, so the process was suspended a few seconds after being
    /// backgrounded and the sleep never completed. The journal showed "armed" and
    /// nothing after it — a start that was never attempted, which is exactly the
    /// reading a careless version of this probe would have reported as "starting
    /// in the background does not work".
    ///
    /// Hanging it off `didEnterBackgroundNotification` fixes both halves: the
    /// assertion is taken at a point where it is granted, and the probe is
    /// guaranteed to run with `applicationState == .background` rather than
    /// merely hoping to.
    static func armIfRequested() {
        let delay = UserDefaults.standard.integer(forKey: "ScribeBackgroundStartAfter")
        guard delay > 0, observer == nil else { return }

        // Armed standby's whole claim is that it converts a background start from
        // impossible into routine, and that claim is worth exactly as much as the
        // measurement behind it. This flag runs the identical background start,
        // with standby armed in the foreground first, so the two journals can be
        // read side by side: same code, same launch mechanism, same delay, one
        // difference.
        let armFirst = UserDefaults.standard.bool(forKey: "ScribeProbeArmStandby")
        if armFirst { armStandbyWhenActive() }

        // The positive control, and it is not optional.
        //
        // A probe that only ever fails proves nothing: the failure could be the
        // background restriction, or it could be that the probe itself is wrong,
        // or that something about being launched by `devicectl` leaves the app in
        // a state where recording never works. Running the identical code in the
        // foreground is what separates those, and only if it succeeds there does
        // the background result mean what it appears to mean.
        if UserDefaults.standard.bool(forKey: "ScribeProbeInForeground") {
            WatchCommandJournal.record("probe: armed as FOREGROUND control")
            // Counting from launch was not good enough here either: twice the
            // phone locked itself within the delay, the app was backgrounded and
            // suspended, and the control silently never ran. Waiting for
            // didBecomeActive means it fires in the state it is supposed to test,
            // or visibly not at all.
            observer = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        guard let armed = observer else { return }
                        NotificationCenter.default.removeObserver(armed)
                        observer = nil
                        WatchCommandJournal.record(
                            "probe: became active, phase=\(WatchCommandJournal.phase())")
                        Task { @MainActor in await run(raw: false) }
                    }
                }
            return
        }

        WatchCommandJournal.record("probe: armed, firing \(delay)s after backgrounding")

        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard let armed = observer else { return }
                    // One shot. A recorder that restarted itself every time the
                    // app was backgrounded would be a much worse bug than the one
                    // being investigated.
                    NotificationCenter.default.removeObserver(armed)
                    observer = nil

                    let assertion = UIApplication.shared.beginBackgroundTask(
                        withName: "Scribe background start probe")
                    WatchCommandJournal.record(
                        "probe: backgrounded, assertion=\(assertion != .invalid)")

                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(delay))
                        // Never the raw probe when standby is armed. It takes the
                        // shared session over for itself, which would tear down
                        // the very pipeline being tested and turn a measurement
                        // of standby into a measurement of the probe.
                        await run(raw: !armFirst)
                        if assertion != .invalid {
                            UIApplication.shared.endBackgroundTask(assertion)
                        }
                    }
                }
            }
    }

    /// Arms standby once the app is genuinely in the foreground.
    ///
    /// Waiting for `didBecomeActive` rather than arming from `init` is the same
    /// lesson the rest of this file records: arming *is* an audio-session
    /// activation, so doing it before the app is active would fail for the exact
    /// reason under investigation and the probe would then be measuring its own
    /// mistake.
    private static func armStandbyWhenActive() {
        guard armObserver == nil else { return }
        armObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard let armed = armObserver else { return }
                    NotificationCenter.default.removeObserver(armed)
                    armObserver = nil
                    let engine = AppObjects.engine
                    engine.arm()
                    WatchCommandJournal.record("""
                        probe/standby: arm requested in foreground, \
                        isArmed=\(engine.isArmed) error=\(engine.lastError ?? "none")
                        """)
                }
            }
    }

    /// Tries to capture audio with the plainest possible AVFoundation setup.
    ///
    /// This runs before the real recorder is asked to start, and it exists to
    /// stop one wrong conclusion. `RecordingEngine` configures its session with
    /// six category options — `.mixWithOthers`, `.defaultToSpeaker`, Bluetooth
    /// HFP and the rest — each of them justified for a meeting recorder in the
    /// foreground, and any one of them could plausibly be the thing iOS refuses
    /// in the background. "Starting audio in the background is impossible" and
    /// "our particular session configuration is refused in the background" are
    /// completely different findings with completely different fixes, and the
    /// error the recorder reports cannot tell them apart.
    ///
    /// So: `.record`, `.default`, no options, a bare `AVAudioEngine`, a tap on the
    /// input node. If this cannot start either, the restriction is iOS's and the
    /// feature is not deliverable as designed. If it can, the recorder's
    /// configuration is the problem and that is fixable.
    ///
    /// Only worth running in the background, where the two explanations are
    /// genuinely confusable. Run in the foreground it took the whole app down —
    /// hijacking the shared `AVAudioSession` out from under a live
    /// `RecordingEngine` is not something this codebase supports, and proving that
    /// was never the point. The foreground control uses the real recorder, which
    /// is better evidence anyway because it is the path that ships.
    ///
    /// Each step is journalled as it happens rather than accumulated into one
    /// line at the end. The first version built up a string and wrote it last,
    /// so when it crashed it took the entire diagnosis with it and left only
    /// silence — the same failure mode this whole probe exists to avoid.
    private static func probeRawCapture() async {
        let session = AVAudioSession.sharedInstance()
        WatchCommandJournal.record(
            "probe/raw: permission=\(AVAudioApplication.shared.recordPermission.rawValue)")
        do {
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            WatchCommandJournal.record("probe/raw: setActive=ok")
        } catch {
            WatchCommandJournal.record(
                "probe/raw: setActive=FAILED(\(error.localizedDescription))")
            return
        }

        WatchCommandJournal.record("""
            probe/raw: sessionInputChannels=\(session.inputNumberOfChannels) \
            sampleRate=\(session.sampleRate)
            """)

        let engine = AVAudioEngine()
        let inputFormat = engine.inputNode.outputFormat(forBus: 0)
        WatchCommandJournal.record("""
            probe/raw: nodeFormat=\(Int(inputFormat.sampleRate))Hz/\
            \(inputFormat.channelCount)ch
            """)

        // A zero-rate or zero-channel input format is its own diagnosis: the
        // session activated but handed over no input, which is a different failure
        // from the engine refusing to run. It is also the shape that makes
        // `installTap` throw an Objective-C exception and take the process with
        // it, so this guard is load-bearing and not merely informative.
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            WatchCommandJournal.record("probe/raw: RESULT no input format")
            try? session.setActive(false)
            return
        }

        let counter = BufferCounter()
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { _, _ in
            counter.bump()
        }
        do {
            try engine.start()
            WatchCommandJournal.record("probe/raw: engineStart=ok")
        } catch {
            let nsError = error as NSError
            WatchCommandJournal.record("""
                probe/raw: engineStart=FAILED(code=\(nsError.code) \
                \(error.localizedDescription))
                """)
            engine.inputNode.removeTap(onBus: 0)
            try? session.setActive(false)
            return
        }

        try? await Task.sleep(for: .seconds(2))
        WatchCommandJournal.record("probe/raw: RESULT buffers=\(counter.value)")
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        try? session.setActive(false)
    }

    private static func run(raw: Bool) async {
        if raw { await probeRawCapture() }

        let engine = AppObjects.engine
        let phase = WatchCommandJournal.phase()
        let baseline = engine.micCallbacks

        WatchCommandJournal.record("""
            probe: firing phase=\(phase) state=\(engine.state.rawValue) \
            micCallbacks=\(baseline) isArmed=\(engine.isArmed)
            """)

        guard engine.state == .idle else {
            WatchCommandJournal.record("probe: ABORTED, recorder was not idle")
            return
        }

        engine.start()

        let left = await waitUntil(seconds: 4) {
            engine.state != .idle || engine.lastError != nil
        }
        WatchCommandJournal.record("""
            probe: after start phase=\(WatchCommandJournal.phase()) \
            state=\(engine.state.rawValue) settled=\(left) \
            error=\(engine.lastError ?? "none")
            """)

        guard engine.state != .idle else {
            WatchCommandJournal.record("probe: RESULT start refused in the background")
            return
        }

        // The claim that matters. A recorder in `.recording` with a frozen buffer
        // count is not recording anything, and that is precisely the shape a
        // refused background activation takes from the outside.
        let flowing = await waitUntil(seconds: 3) { engine.micCallbacks > baseline }
        WatchCommandJournal.record("""
            probe: audio flowing=\(flowing) micCallbacks=\(engine.micCallbacks) \
            micLevel=\(String(format: "%.4f", engine.micLevel)) \
            rms=\(String(format: "%.5f", engine.currentMicRMS))
            """)

        let sessionID = engine.currentSession?.id.uuidString ?? "unknown"
        WatchCommandJournal.record("probe: session=\(sessionID)")

        // Left running for a while so the file is long enough to be checked off
        // the device with `afinfo` rather than merely reported on from inside the
        // process that wrote it.
        for _ in 0..<captureSeconds {
            try? await Task.sleep(for: .seconds(1))
        }
        WatchCommandJournal.record("""
            probe: before stop phase=\(WatchCommandJournal.phase()) \
            state=\(engine.state.rawValue) micCallbacks=\(engine.micCallbacks) \
            mediaElapsed=\(String(format: "%.2f", engine.mediaElapsed))
            """)

        engine.stop()
        let stopped = await waitUntil(seconds: 15) { engine.state == .idle }
        let saved = engine.sessions.first { $0.id.uuidString == sessionID }
        WatchCommandJournal.record("""
            probe: RESULT stopped=\(stopped) state=\(engine.state.rawValue) \
            sessionDuration=\(saved.map { String(format: "%.2f", $0.duration) } ?? "unknown") \
            error=\(engine.lastError ?? "none")
            """)
    }

    /// Counts tap callbacks from the audio thread.
    ///
    /// The tap runs on a real-time thread and the reader is on the main actor, so
    /// the count needs a lock rather than a plain `var`. `OSAllocatedUnfairLock`
    /// is what the rest of this codebase uses for the same job.
    private final class BufferCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func bump() {
            lock.lock()
            count += 1
            lock.unlock()
        }
        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    private static func waitUntil(seconds: Int, _ condition: () -> Bool) async -> Bool {
        if condition() { return true }
        for _ in 0..<(seconds * 20) {
            try? await Task.sleep(for: .milliseconds(50))
            if condition() { return true }
        }
        return condition()
    }
}

#endif
