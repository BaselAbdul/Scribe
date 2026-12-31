#if os(macOS)
import Foundation
import Observation
import os
import ScribeCore

/// Always Listening: keep the microphone open, and turn whatever is said into
/// ordinary recordings.
///
/// The shape of this is worth stating plainly, because the obvious reading of
/// "always listening" is a single endless recording and that is not what this
/// does. There are two states that alternate all day:
///
/// **Listening.** A `SpeechGate` holds the microphone open and measures the
/// room. Nothing is written; no session exists. On a normal day this is where
/// nearly all the time goes, and it costs no disk at all — which is the whole
/// design, because continuous recording at 29 MB an hour is not something this
/// machine has room for.
///
/// **Capturing.** Somebody started talking, so `RecordingEngine` is recording a
/// perfectly ordinary session, seeded with the couple of seconds the gate had
/// already buffered so the first word is not clipped. When the room goes quiet
/// for long enough the recording stops, the session is saved, and the mode goes
/// back to listening.
///
/// So each conversation is a normal `Session` — playable, transcribable, and
/// ready for the ChatGPT hand-off through exactly the same paths a manual
/// recording uses. This type owns no writing machinery of its own and must not
/// acquire any: it decides *when* to record and `RecordingEngine` decides how.
@MainActor
@Observable
public final class AlwaysListeningController {

    /// What the mode is doing, in the terms the interface reports.
    public enum Mode: Sendable, Equatable {
        /// Not armed.
        case off
        /// Armed, microphone open, waiting for somebody to speak.
        case listening
        /// A conversation is being recorded.
        case capturing
        /// A conversation is being closed and saved.
        case saving
        /// Armed but suspended by the user. Distinct from `off`: the mode is
        /// still on, the microphone is closed, and resuming takes one click.
        case paused
        /// Armed, but standing aside because the user started a recording of
        /// their own. Two recorders cannot share the one engine, and the
        /// deliberate one wins.
        case yielding
        /// Armed but unable to run, with the reason.
        case blocked(String)

        /// Whether the microphone is open. What the menu bar must never get
        /// wrong.
        public var isMicrophoneOpen: Bool {
            self == .listening || self == .capturing
        }

        /// Whether audio is reaching the disk right now.
        ///
        /// `saving` counts: the container is still being closed, so the honest
        /// answer to "is it recording me" is yes until that lands.
        public var isCapturing: Bool {
            self == .capturing || self == .saving
        }

        public var isArmed: Bool { self != .off }
    }

    // MARK: Observable state

    public private(set) var mode: Mode = .off
    /// Conversations kept this run.
    public private(set) var conversationsCaptured = 0
    /// Conversations recorded and thrown away for containing nothing worth
    /// keeping. Shown because a mode that silently deletes its own output
    /// should be seen doing it.
    public private(set) var emptyConversationsDiscarded = 0
    /// Bytes on disk from conversations kept this run, for reporting what the
    /// mode actually costs rather than what it was estimated to cost.
    public private(set) var bytesCaptured: Int64 = 0
    /// Sessions recorded but not yet transcribed.
    public private(set) var pendingTranscriptions = 0
    /// When the mode was last armed.
    public private(set) var armedAt: Date?
    /// Plain-language note about the last conversation, for the panel.
    public private(set) var lastConversationSummary: String?
    /// The measured noise floor and the level speech has to beat, exposed so a
    /// gate that is not triggering can be diagnosed by looking at it rather
    /// than by guessing.
    public private(set) var noiseFloor: Double = 0
    public private(set) var speechThreshold: Double = 0
    /// Seconds of the current conversation that contained speech.
    public private(set) var voicedSeconds: TimeInterval = 0
    /// Seconds of the current conversation in which the computer was playing
    /// speech — the other end of a call, typically.
    ///
    /// Published for the same reason the noise floor is: this is now half of
    /// what decides when a conversation ends, and a mode that will not close
    /// one should be diagnosable by looking at a number rather than by
    /// guessing which source is holding it open.
    public private(set) var systemSpeechSeconds: TimeInterval = 0

    // MARK: Private

    private let log = Logger(subsystem: "com.scribe.app", category: "AlwaysListening")
    /// Unowned because the engine owns this. A strong reference would be a
    /// cycle that keeps both alive past process teardown.
    private unowned let engine: RecordingEngine
    private let settings: Settings
    private var tuning: AlwaysListeningTuning
    private var gate: SpeechGate
    private var splitter: SpeechSplitter

    private var timer: Timer?
    private var lastTick: Date?
    /// When the listening gate last opened, for the settle window.
    private var gateOpenedAt: Date?
    private var conversationStartedAt: Date?
    /// Speech in the conversation being closed, captured before the splitter is
    /// reset so the discard rule can still see it.
    ///
    /// Optional so that "nobody measured this" is distinguishable from "this
    /// contained no speech". They lead to opposite decisions, and conflating
    /// them is what would throw away a conversation stopped by the user rather
    /// than by silence — a path that never goes through `closeConversation` and
    /// so never sets this at all.
    private var closingVoicedSeconds: TimeInterval?

    /// The last few minutes of frame energies, oldest first.
    ///
    /// The published `noiseFloor` and `speechThreshold` exist so that a gate
    /// which is not triggering can be diagnosed by looking at it rather than by
    /// guessing. This is the same argument taken one step further: those two
    /// are the gate's conclusions, and this is the evidence they were drawn
    /// from. Without it, "the bar is in the wrong place" and "the microphone is
    /// quieter than anyone thought" are indistinguishable from outside — which
    /// is exactly the confusion that let `absoluteSpeechFloor` be inherited
    /// from a threshold calibrated on synthesised silence and go three orders
    /// of magnitude unexamined against a real room.
    ///
    /// Bounded at ten minutes of frames, which is 6,000 entries and under
    /// 200 KB. It is written on the main actor from the tick that already runs,
    /// so it costs an array append per frame and nothing else.
    private var energyLog: [EnergySample] = []
    private static let energyLogCapacity = 6_000

    /// One measured frame, with the bar it was judged against.
    public struct EnergySample: Sendable, Encodable {
        /// Seconds on the splitter's own clock.
        public let at: TimeInterval
        public let energy: Double
        public let noiseFloor: Double
        public let threshold: Double
        /// `listening` or `capturing` — the two paths measure different things
        /// (the gate's own frames, and samples of the mixer's level meter), so
        /// a reading is not interpretable without knowing which.
        public let phase: String
        /// Whether the computer was playing speech over this frame.
        public let systemSpeech: Bool
    }

    /// Sessions waiting to be transcribed, oldest first.
    private var pending: [UUID] = []
    private var isTranscribing = false
    private var retentionTimer: Timer?
    private var hasRunRetention = false

    public init(engine: RecordingEngine, settings: Settings) {
        self.engine = engine
        self.settings = settings
        var tuning = AlwaysListeningTuning()
        tuning.splitAfterSilenceSeconds = settings.alwaysListeningSplitSilence
        self.tuning = tuning
        self.gate = SpeechGate(tuning: tuning)
        self.splitter = SpeechSplitter(tuning: tuning)
    }

    // MARK: - Public control

    /// Arms the mode and remembers that it is armed.
    public func turnOn() {
        settings.alwaysListeningEnabled = true
        arm(announcing: true)
    }

    /// Exits the mode entirely.
    ///
    /// The conversation in progress, if there is one, is stopped and kept —
    /// audio somebody actually spoke is not thrown away because the mode was
    /// switched off. Only the discard rule decides what is not worth keeping.
    public func turnOff() {
        settings.alwaysListeningEnabled = false
        log.notice("turned off by the user")
        disarm()
        mode = .off
        engine.report(summaryOfRun())
        // Whatever is queued still gets transcribed: the recordings exist, and
        // leaving them untranscribed because the mode was switched off would
        // make turning it off quietly lossy.
        drainTranscriptions()
    }

    /// Suspends capture but stays armed.
    public func pause() {
        guard mode.isArmed, mode != .paused else { return }
        log.notice("paused by the user")
        disarm()
        mode = .paused
        engine.report("Always Listening is paused. The microphone is closed.")
    }

    public func resume() {
        guard mode == .paused || isBlocked else { return }
        arm(announcing: false)
    }

    /// Re-arms the mode on launch if it was on when the app was last quit.
    ///
    /// Deliberately announced. "Until I turn it off" does mean surviving a
    /// relaunch, but a microphone that reopens itself silently is exactly the
    /// kind of surprise that makes someone distrust an app, so the status line
    /// says so and the menu bar shows it.
    public func restoreIfEnabled() {
        guard settings.alwaysListeningEnabled else {
            scheduleRetention()
            return
        }
        log.notice("restoring on launch")
        arm(announcing: true)
    }

    /// Stands the mode down for process exit without forgetting that it was on.
    ///
    /// Distinct from `turnOff`, which is the user's decision and clears the
    /// setting. This one keeps it, so the mode comes back on the next launch.
    public func shutDown() {
        timer?.invalidate()
        timer = nil
        retentionTimer?.invalidate()
        retentionTimer = nil
        gate.stop()
        // Deliberately does not stop a conversation in progress. The app
        // delegate's terminate path already stops the recorder and waits for
        // the audio to be durable, and doing it here as well would race it.
        mode = settings.alwaysListeningEnabled ? .paused : .off
    }

    /// True when the mode is armed but cannot currently run.
    public var isBlocked: Bool {
        if case .blocked = mode { return true }
        return false
    }

    /// One line naming what the mode is doing, for the interface.
    public var statusLine: String {
        switch mode {
        case .off:
            return "Off"
        case .listening:
            return "Listening — nothing is being recorded"
        case .capturing:
            return "Recording this conversation — microphone and system audio"
        case .saving:
            return "Saving the conversation…"
        case .paused:
            return "Paused — the microphone is closed"
        case .yielding:
            return "Standing by while you record"
        case .blocked(let reason):
            return reason
        }
    }

    // MARK: - Arming

    private func arm(announcing: Bool) {
        guard MicCapture.isAuthorized else {
            mode = .blocked("Always Listening needs microphone access. Grant it in "
                          + "System Settings > Privacy & Security > Microphone.")
            log.error("cannot arm: microphone not authorised")
            return
        }

        // Rebuilt rather than reused so a change to the split setting takes
        // effect on the next arm, and so the noise floor is re-measured for
        // wherever the machine now is.
        var tuning = AlwaysListeningTuning()
        tuning.splitAfterSilenceSeconds = settings.alwaysListeningSplitSilence
        self.tuning = tuning
        splitter = SpeechSplitter(tuning: tuning)
        gate = SpeechGate(tuning: tuning)

        armedAt = Date()
        if beginListening(), announcing {
            // Names both sources. This mode records everything audible on the
            // machine, not just the room, and someone who armed it believing
            // otherwise would have agreed to something they did not mean to.
            engine.report("Always Listening is on. Conversations will be recorded "
                          + "from your microphone and your computer's audio, and "
                          + "split automatically; silence is not written to disk.")
        }
        scheduleRetention()
    }

    /// Opens the microphone without recording it.
    @discardableResult
    private func beginListening() -> Bool {
        guard engine.state == .idle else {
            // A recording the user started is in progress. Wait it out rather
            // than fighting it; the tick re-checks.
            mode = .yielding
            startTimer()
            return false
        }
        engine.diskGuard.refresh()
        if engine.diskGuard.availableBytes < settings.alwaysListeningReserveBytes {
            mode = .blocked("Always Listening is paused: only "
                          + engine.diskGuard.formattedAvailable + " free, and it keeps "
                          + ByteCountFormatter.string(
                                fromByteCount: settings.alwaysListeningReserveBytes,
                                countStyle: .file)
                          + " in reserve. You can still record manually.")
            log.error("cannot listen: below the always-listening disk reserve")
            gate.stop()
            startTimer()
            return false
        }
        do {
            try gate.start(deviceUID: settings.preferredMicDeviceUID)
        } catch {
            mode = .blocked("Always Listening could not open the microphone: "
                          + error.localizedDescription)
            log.error("gate start failed: \(error.localizedDescription, privacy: .public)")
            startTimer()
            return false
        }
        gateOpenedAt = Date()
        mode = .listening
        startTimer()
        return true
    }

    private func disarm() {
        gate.stop()
        stopTimer()
        // Snapshot before the reset, not after. Reading it afterwards is always
        // zero, and zero is the value that means "discard this as silence" —
        // so getting this order wrong deletes a conversation somebody actually
        // had, every time the mode is paused or switched off mid-sentence.
        if mode == .capturing || mode == .saving, engine.state.canStop {
            closingVoicedSeconds = splitter.voicedSeconds
            splitter.reset()
            engine.stop()
        } else {
            splitter.reset()
        }
    }

    // MARK: - Timer

    /// Two cadences, because the two states are watching different things.
    ///
    /// Listening drains a queue of energy frames the gate has already measured,
    /// so polling slowly loses nothing — every frame still arrives, with its
    /// true duration, just in batches. Capturing samples the mixer's level
    /// meter live, where the poll rate *is* the resolution. Half a second while
    /// idle rather than a tenth means the main thread wakes twice a second
    /// instead of ten times for however many hours the mode is armed, and the
    /// added onset latency is absorbed entirely by the pre-roll.
    private var tickInterval: TimeInterval {
        switch mode {
        case .capturing: return tuning.frameSeconds
        default: return 0.5
        }
    }

    private func startTimer() {
        let interval = tickInterval
        if let timer, abs(timer.timeInterval - interval) < 0.001 { return }
        stopTimer()
        lastTick = Date()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        lastTick = nil
    }

    private func tick() {
        let now = Date()
        let delta = lastTick.map { now.timeIntervalSince($0) } ?? tuning.frameSeconds
        lastTick = now

        switch mode {
        case .off, .paused, .saving:
            return

        case .yielding:
            // The user's recording finished, so the mode can have the engine
            // back.
            if engine.state == .idle { beginListening() }

        case .blocked:
            // Retry the things that can come back on their own — disk freed,
            // permission granted — but not on every tick.
            engine.diskGuard.refresh()
            if MicCapture.isAuthorized,
               engine.diskGuard.availableBytes >= settings.alwaysListeningReserveBytes,
               engine.state == .idle {
                log.notice("the block cleared; listening again")
                beginListening()
            }

        case .listening:
            guard engine.state == .idle else {
                gate.stop()
                mode = .yielding
                return
            }
            for energy in gate.drainEnergies() {
                let event = splitter.append(energy: energy, duration: tuning.frameSeconds)
                recordEnergy(energy, phase: "listening")
                publishGateReadings()
                if case .conversationBegan = event {
                    // Ignore onsets while the floor is still learning the room,
                    // but keep feeding it: the reset clears the phase and the
                    // run counters without discarding the floor estimate, so
                    // the audio that caused this still teaches the gate.
                    if let since = gateOpenedAt,
                       Date().timeIntervalSince(since) < tuning.settleSeconds {
                        splitter.reset()
                        continue
                    }
                    openConversation()
                    return
                }
            }
            publishGateReadings()
            drainTranscriptions()

        case .capturing:
            guard engine.state == .recording else {
                // Paused by the disk guard, or stopped by something else — the
                // auto-stop timer, or the user pressing Stop. Either way this
                // conversation is over.
                if engine.state == .idle { finishAfterExternalStop() }
                return
            }
            if engine.diskGuard.availableBytes < settings.alwaysListeningReserveBytes {
                log.error("below the disk reserve mid-conversation; closing it")
                closeConversation(reason: "the disk reserve was reached",
                                  voicedSeconds: splitter.voicedSeconds)
                return
            }
            // Both sides of the call, not just this end. On a meeting where
            // the user listens more than they talk, the microphone is quiet for
            // minutes at a stretch while everybody else is speaking, and
            // judging on the microphone alone closed the conversation 25 s in —
            // then opened a new one when the user next said something. That
            // chopped a meeting into fragments and lost every part where they
            // were listening.
            //
            // Consuming rather than sampling, so a verdict that arrived between
            // two ticks still counts; see `takeSystemSpeechObserved`.
            if engine.takeSystemSpeechObserved() { lastSystemSpeechAt = now }
            let systemSpeech = lastSystemSpeechAt.map {
                now.timeIntervalSince($0) < Self.systemSpeechHold
            } ?? false
            if systemSpeech { systemSpeechSeconds += delta }
            let micRMS = Double(engine.currentMicRMS)
            let event = splitter.append(energy: micRMS,
                                        duration: delta,
                                        systemSpeech: systemSpeech)
            recordEnergy(micRMS, phase: "capturing", systemSpeech: systemSpeech)
            publishGateReadings()
            if case .conversationEnded(_, _, let voiced) = event {
                closeConversation(reason: heldOpenBySystemAudio
                                    ? "both the room and the call went quiet"
                                    : "the room went quiet",
                                  voicedSeconds: voiced)
            }
        }

        startTimer()
    }

    private func publishGateReadings() {
        noiseFloor = splitter.noiseFloor
        speechThreshold = splitter.speechThreshold
        voicedSeconds = splitter.voicedSeconds
    }

    /// Whether the conversation now closing had been kept alive by the other
    /// end of a call at any point. Only used to word the log line, but it is
    /// the distinction worth having there: "the room went quiet" and "both
    /// sides went quiet" are different events, and the second one is the whole
    /// reason this mode is usable on a call.
    private var heldOpenBySystemAudio: Bool { systemSpeechSeconds > 0 }

    /// How long one "the far end is talking" result keeps counting for.
    ///
    /// The recogniser reports several times a second while somebody speaks, but
    /// not on every tick: measured at 160 results over 30 s of continuous
    /// far-end speech, against a tick that runs ten times a second. Counting
    /// only the ticks that happened to catch a result read that 30 s as 4.6 s.
    ///
    /// That under-count does not change whether a conversation stays open — the
    /// gaps between results are a fifth of a second against a split gap of
    /// twenty-five — but it does change `voicedSeconds`, which is the number
    /// the discard rule judges a conversation on. A meeting the user mostly
    /// listened to would have had six sevenths of its speech gone missing from
    /// that total.
    ///
    /// Two seconds is longer than any gap between results while somebody is
    /// talking, and an order of magnitude shorter than the split gap, so it can
    /// never hold a conversation open on its own.
    private static let systemSpeechHold: TimeInterval = 2.0
    /// When the far end was last heard, for the hold above.
    private var lastSystemSpeechAt: Date?

    private func recordEnergy(_ energy: Double, phase: String, systemSpeech: Bool = false) {
        energyLog.append(EnergySample(at: splitter.elapsed,
                                      energy: energy,
                                      noiseFloor: splitter.noiseFloor,
                                      threshold: splitter.speechThreshold,
                                      phase: phase,
                                      systemSpeech: systemSpeech))
        if energyLog.count > Self.energyLogCapacity {
            energyLog.removeFirst(energyLog.count - Self.energyLogCapacity)
        }
    }

    /// The frames measured recently, for a diagnostic dump.
    public func recentEnergySamples() -> [EnergySample] { energyLog }

    // MARK: - Conversations

    private func openConversation() {
        guard engine.state == .idle else { return }

        // Read the pre-roll before closing the gate: it is the last two seconds
        // the gate buffered, and it contains the speech that triggered this.
        let preRoll = gate.preRollSamples()
        gate.stop()

        var options = RecordingEngine.StartOptions()
        options.origin = .alwaysListening
        // Both sources. On a video call the microphone hears only this end of
        // it — the people on the other end arrive as system audio — so a
        // microphone-only capture would have recorded half of every meeting
        // and given no sign that the other half was missing.
        options.microphoneOnly = false
        // But only the mix is written. Both sources are captured and mixed;
        // the separate per-source tracks would nearly triple the bytes, and
        // playback and transcription both read the mix anyway.
        options.mixedTrackOnly = true
        // Whisper runs once per conversation when it ends, not continuously for
        // however many hours the mode is armed. Live transcription all day is a
        // battery and thermal problem on a laptop, and per-conversation
        // transcription is what the segmentation model wants anyway.
        options.liveTranscription = false
        // But a recogniser does run over system audio, for exactly as long as
        // this conversation lasts, purely to answer "is the far end talking".
        // That is what lets the split decision hear both ends of a call rather
        // than only this one, and it is affordable precisely because it is
        // scoped here: a conversation is a small fraction of an armed day, and
        // nothing runs while the mode is merely listening.
        options.watchSystemSpeech = true
        options.minimumFreeBytes = settings.alwaysListeningReserveBytes
        options.preRoll = preRoll

        engine.start(options: options)

        guard engine.state == .recording else {
            mode = .blocked(engine.lastError
                            ?? "Always Listening could not start a recording.")
            log.error("conversation start failed")
            startTimer()
            return
        }
        conversationStartedAt = Date()
        systemSpeechSeconds = 0
        lastSystemSpeechAt = nil
        mode = .capturing
        startTimer()
        let seconds = String(format: "%.1f", Double(preRoll.count) / AudioFormats.sampleRate)
        log.notice("conversation opened with \(seconds, privacy: .public)s of pre-roll")
    }

    private func closeConversation(reason: String, voicedSeconds: TimeInterval) {
        guard engine.state.canStop else { return }
        closingVoicedSeconds = voicedSeconds
        splitter.reset()
        mode = .saving
        startTimer()
        log.notice("closing the conversation: \(reason, privacy: .public)")
        // `onRecordingFinished` picks it up from here. Stop returns as soon as
        // the audio is durable, so this is not a wait.
        engine.stop()
    }

    /// The conversation ended without this type asking — the user pressed Stop,
    /// or the auto-stop timer fired. Treated as a split: the session is judged
    /// and the mode re-arms.
    private func finishAfterExternalStop() {
        splitter.reset()
        conversationStartedAt = nil
        if mode.isArmed, mode != .paused { beginListening() }
    }

    /// Judges a finished conversation and re-arms.
    ///
    /// Wired to `RecordingEngine.onRecordingFinished`, which fires once the
    /// audio is on disk and the session is saved.
    func handleFinishedRecording(_ session: Session) {
        // A manual recording finishing while the mode was standing aside. Not
        // this type's business, and certainly not something to judge or delete.
        guard session.isAlwaysListening else {
            if mode == .yielding { beginListening() }
            return
        }

        // `voicedSeconds` is the live published figure, and it is the right
        // fallback: the paths that do not set `closingVoicedSeconds` are the
        // ones where something outside this type stopped the recording, and the
        // last reading taken while it was still running is the best measurement
        // that exists. Defaulting to zero instead would silently delete it.
        let voiced = closingVoicedSeconds ?? voicedSeconds
        closingVoicedSeconds = nil
        conversationStartedAt = nil

        // Silence-only and near-empty conversations are thrown away rather than
        // left to clutter the list. A cough, a door, or a chair is enough to
        // trip the onset detector, and a session per chair leg is worse than
        // useless — it is the thing that would make the user turn the mode off.
        let tooShort = session.duration < tuning.minimumConversationSeconds
        let tooQuiet = voiced < tuning.minimumSpeechSeconds
        if tooShort || tooQuiet {
            let why = tooShort
                ? "only \(formatDuration(session.duration)) long"
                : "only \(String(format: "%.1f", voiced))s of speech in it"
            engine.discardSession(session.id, reason: "always-listening: \(why)")
            emptyConversationsDiscarded += 1
            lastConversationSummary = "Discarded a conversation with \(why)."
        } else {
            conversationsCaptured += 1
            bytesCaptured += session.totalByteCount
            pending.append(session.id)
            pendingTranscriptions = pending.count
            lastConversationSummary = "Kept \(formatDuration(session.duration)) "
                                    + "(\(Format.bytes(session.totalByteCount)))."
            log.notice("""
                kept \(session.id.uuidString, privacy: .public): \
                \(String(format: "%.1f", session.duration), privacy: .public)s, \
                \(session.totalByteCount, privacy: .public) bytes, \
                \(String(format: "%.1f", voiced), privacy: .public)s voiced, \
                \(String(format: "%.1f", self.systemSpeechSeconds), privacy: .public)s of it \
                from the computer's audio
                """)
        }

        // Back to listening before transcribing, so the microphone is open
        // again for whatever is said next. Audio that is not captured cannot be
        // recovered; a transcript can always be produced later.
        //
        // `capturing` as well as `saving`, because a conversation the user
        // stopped by hand never passed through `closeConversation` and so never
        // reached `saving`. Without it the mode would sit in `capturing` with
        // nothing recording until the next tick noticed.
        if mode == .saving || mode == .capturing { beginListening() }
        drainTranscriptions()
    }

    // MARK: - Transcription

    /// Transcribes finished conversations one at a time, in the gaps.
    ///
    /// `RecordingEngine.transcribeSession` refuses to run while a recording is
    /// in progress, and that guard is left alone rather than relaxed: the point
    /// of transcribing per conversation is that whisper runs when the machine is
    /// otherwise idle. So the queue drains during the silence that ended a
    /// conversation, which is exactly when there is capacity for it, and waits
    /// if somebody starts talking again first.
    ///
    /// The consequence is worth being honest about: a continuously busy day
    /// leaves transcripts queued for as long as it stays busy. The recordings
    /// are safe on disk throughout, and the queue drains at the first quiet
    /// spell or when the mode is turned off.
    private func drainTranscriptions() {
        pendingTranscriptions = pending.count
        guard !isTranscribing, !pending.isEmpty, engine.state == .idle else { return }
        let id = pending.removeFirst()
        pendingTranscriptions = pending.count
        isTranscribing = true
        Task { [weak self] in
            guard let self else { return }
            // The far-end recogniser is dismissed asynchronously when a
            // conversation ends, and whisper starts immediately afterwards.
            // Nothing wants those two overlapping on the GPU, and this side of
            // it is deliberately unhurried.
            await self.engine.awaitSystemSpeechWatchTeardown()
            await self.engine.transcribeSession(id)
            self.isTranscribing = false
            self.drainTranscriptions()
        }
    }

    // MARK: - Retention

    /// Runs the retention sweep shortly after arming, then daily.
    ///
    /// Not immediately on launch. `loadAll()` is one read per session and this
    /// machine has demonstrated what that costs when the volume is under
    /// pressure, so it waits for the launch to finish rather than joining the
    /// queue for the disk.
    private func scheduleRetention() {
        guard retentionTimer == nil else { return }
        if !hasRunRetention {
            hasRunRetention = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(90))
                await self?.runRetention()
            }
        }
        let t = Timer(timeInterval: 24 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.runRetention() }
        }
        RunLoop.main.add(t, forMode: .common)
        retentionTimer = t
    }

    /// Deletes always-listening recordings older than the retention setting.
    ///
    /// The scoping is the important part, and it is deliberately belt and
    /// braces. `AlwaysListeningRetention` already requires an exact
    /// `.alwaysListening` origin, which excludes both manual recordings and
    /// every session recorded before the field existed. This then re-reads each
    /// candidate from disk and checks it again immediately before deleting it,
    /// so a stale list, a race with a rename, or a future bug in the rule
    /// cannot turn into a deleted recording that somebody made on purpose.
    public func runRetention() async {
        let days = settings.alwaysListeningRetentionDays
        guard days > 0 else {
            log.info("retention is off; keeping every always-listening recording")
            return
        }
        let store = engine.store
        let expired = await Task.detached(priority: .background) {
            AlwaysListeningRetention.expiredSessionIDs(in: store.loadAll(),
                                                       retentionDays: days)
        }.value
        guard !expired.isEmpty else { return }

        var deleted = 0
        var freed: Int64 = 0
        for id in expired {
            guard let session = try? store.load(id: id), session.isAlwaysListening else {
                log.error("""
                    retention refused \(id.uuidString, privacy: .public): \
                    it is not an always-listening recording
                    """)
                continue
            }
            freed += store.diskUsage(for: id)
            engine.discardSession(id, reason: "always-listening retention: older than \(days) days")
            deleted += 1
        }
        guard deleted > 0 else { return }
        log.notice("""
            retention removed \(deleted, privacy: .public) recording(s), \
            \(freed, privacy: .public) bytes
            """)
        engine.report("Always Listening removed \(deleted) recording(s) older than "
                      + "\(days) days, freeing \(Format.bytes(freed)). Recordings you "
                      + "made yourself are never removed.")
    }

    // MARK: - Reporting

    private func summaryOfRun() -> String {
        guard conversationsCaptured > 0 || emptyConversationsDiscarded > 0 else {
            return "Always Listening is off. Nothing was recorded."
        }
        var line = "Always Listening is off. Kept \(conversationsCaptured) conversation(s)"
        if bytesCaptured > 0 { line += " (\(Format.bytes(bytesCaptured)))" }
        if emptyConversationsDiscarded > 0 {
            line += ", discarded \(emptyConversationsDiscarded) with nothing in them"
        }
        return line + "."
    }
}

/// Byte formatting, local to this file so the audio layer does not depend on
/// the app target's `Format`.
private enum Format {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
#endif
