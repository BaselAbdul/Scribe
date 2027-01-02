import AVFoundation
import Foundation
import Observation
import os
import ScribeCore
import ScribeTranscribe

// Conditionals rather than a second target. `RecordingEngine` is nearly all
// shared: the timeline, the pause gate, the disk guard, the segment writers,
// the auto-stop timer and the whole session lifecycle are identical on both
// platforms. What differs is which sources exist and which system events can
// take them away, and splitting the type in two would mean maintaining two
// copies of the 80% that is the same in order to isolate the 20% that is not.
#if os(macOS)
import AppKit
import CoreAudio
#else
import UIKit
#endif

/// Holds the pieces the audio callbacks touch.
///
/// Capture callbacks arrive on realtime audio threads and must never reach into
/// `RecordingEngine`, which is main-actor isolated. They talk to this instead:
/// every member is independently thread-safe, and `writesEnabled` is the pause
/// gate.
final class CaptureSink: @unchecked Sendable {
    let mixer: AudioMixer
    let micRecorder: SegmentedRecorder?
    let systemRecorder: SegmentedRecorder?
    let mixedRecorder: SegmentedRecorder?
    private let gate = OSAllocatedUnfairLock(initialState: false)
    private let micGate = OSAllocatedUnfairLock(initialState: true)

    var writesEnabled: Bool {
        get { gate.withLock { $0 } }
        set { gate.withLock { $0 = newValue } }
    }

    /// The mute gate: microphone frames are dropped while this is false, and
    /// everything else about the recording carries on.
    ///
    /// A second gate rather than a mode on the first one, because the two mean
    /// different things and compose. Pause stops the whole recording; mute
    /// stops one source of it. A muted recording that is then paused and
    /// resumed has to come back muted, and one flag could not say that.
    ///
    /// Note the initial value is `true` while `writesEnabled` starts `false`:
    /// unmuted is the resting state of a microphone, and a sink that started
    /// muted would silently drop the first frames of every recording if
    /// anything ever forgot to open it.
    var micWritesEnabled: Bool {
        get { micGate.withLock { $0 } }
        set { micGate.withLock { $0 = newValue } }
    }

    init(mixer: AudioMixer,
         micRecorder: SegmentedRecorder?,
         systemRecorder: SegmentedRecorder?,
         mixedRecorder: SegmentedRecorder?) {
        self.mixer = mixer
        self.micRecorder = micRecorder
        self.systemRecorder = systemRecorder
        self.mixedRecorder = mixedRecorder
    }
}

/// The recorder, as the UI sees it.
///
/// Owns the capture layer, the rolling-segment writers, the auto-stop timer and
/// the disk guard, and exposes exactly the state the interface binds to.
@MainActor
@Observable
public final class RecordingEngine {

    // MARK: Observable state

    public private(set) var state: RecordingState = .idle {
        didSet { updateDeepTranscriptHold() }
    }
    public private(set) var currentSession: Session?
    public private(set) var sessions: [Session] = [] { didSet { sessionsVersion &+= 1 } }
    /// Goes up with every change, so that nobody has to compare a whole library to find out
    /// whether there was one.
    @ObservationIgnored private var sessionsVersion = 0

    /// 0...1, suitable for a level meter. RMS, not peak, so it looks like a
    /// level meter rather than a strobe.
    public internal(set) var micLevel: Float = 0
    public private(set) var systemLevel: Float = 0

    /// Recorded audio duration, excluding pauses. This is what the timer shows.
    public private(set) var mediaElapsed: TimeInterval = 0
    /// Time since start including pauses.
    public private(set) var wallElapsed: TimeInterval = 0
    /// Countdown when an auto-stop timer is set; `nil` means run indefinitely.
    public private(set) var remaining: TimeInterval?

    public internal(set) var lastError: String?
    public internal(set) var statusMessage: String?
    #if os(macOS)
    public private(set) var inputDevices: [AudioInputDevice] = []
    #endif

    /// Diagnostics surfaced in the UI, because a tap that produces zero
    /// callbacks is the signature of a silent denial and the user deserves to
    /// be told rather than handed an empty file.
    public private(set) var systemTapCallbacks = 0
    public internal(set) var micCallbacks = 0
    public private(set) var systemAudioActive = false

    #if os(iOS)
    /// Armed standby is holding the microphone open so a start from the watch
    /// does not have to activate a session iOS would refuse it.
    ///
    /// This is emphatically **not** recording. Nothing is being written to disk
    /// and no session exists. Any interface showing this has to make that
    /// distinction unmistakable, because the cost of getting it wrong is a user
    /// who believes a conversation was captured when it was not.
    public internal(set) var isArmed = false
    /// When arming happened, for the idle countdown and so the UI can say how
    /// long the microphone has been held.
    public internal(set) var armedSince: Date?
    /// Why standby ended when it ended by itself, so a user who comes back to a
    /// disarmed phone is told rather than left to wonder.
    public internal(set) var armedEndedReason: String?
    #endif

    #if os(macOS)
    /// Why the speech watch is not running, when a recording asked for one.
    /// Reported rather than escalated: the recording is unaffected, and only
    /// the ability to notice that the far end of a call is talking is lost.
    public private(set) var systemSpeechWatchError: String?
    /// Detector verdicts received, and how many of them found speech. Exposed
    /// so a watch that is running but being fed nothing can be told apart from
    /// one that is hearing music — which are the two ways this can look wrong
    /// and have completely different causes.
    public private(set) var systemSpeechResults = 0
    public private(set) var systemSpeechDetections = 0
    #endif

    #if os(iOS)
    /// Set when an interruption ended without the system's blessing to
    /// resume. The recording is paused and intact; only the user can restart
    /// it, so the interface has to offer a button rather than assume.
    public private(set) var awaitingManualResume = false
    /// Holes in the current recording, carried into the session on stop so a
    /// recording with a gap in it says so.
    public private(set) var interruptions: [Session.Interruption] = []
    /// Route the microphone is currently coming through, for the UI.
    public private(set) var inputRouteDescription: String = "Unknown"
    /// Counters the simulator harness reads.
    public private(set) var routeChanges = 0
    public private(set) var mediaServicesResets = 0
    #endif

    /// Recordings found on launch with segments that were never joined,
    /// i.e. sessions whose process died mid-meeting. Non-empty means the UI
    /// should be offering to reassemble them.
    public private(set) var recoverableSessions: [SessionRecovery.Orphan] = []
    /// Interrupted recordings that recovery has already been run on and could
    /// not rescue. Reported with their reason and their own choices rather
    /// than offered again, so a doomed recording is named once instead of
    /// re-appearing in the offer after every attempt.
    public private(set) var unrecoverableSessions: [SessionRecovery.Orphan] = []
    public private(set) var isRecovering = false
    /// Human-readable result of the last reassembly, for the UI and the
    /// verification harness.
    public private(set) var lastRecoveryReport: String?

    /// Set while a recording is paused because the machine is going to sleep,
    /// so `didWake` knows to resume it and the UI can say why it stopped.
    public private(set) var isPausedForSleep = false
    /// Counters the soak test reads to prove the recorder survived the events
    /// rather than merely not crashing.
    public private(set) var sleepWakeCycles = 0
    public private(set) var outputDeviceChanges = 0
    public private(set) var inputDeviceChanges = 0
    /// How many times microphone capture was torn down and rebuilt around a
    /// device change or a wake. Distinct from `inputDeviceChanges`, which
    /// counts notifications — several of which can describe one real change.
    public private(set) var micRestarts = 0

    /// Where the last export was written, so the UI can reveal it.
    public private(set) var lastExportURL: URL?
    public private(set) var lastExportSummary: String?

    /// Set while a stopped recording's transcript is still being finalised.
    ///
    /// The distinction this draws is the whole point. Stopping used to be one
    /// indivisible operation that did not return until the transcript was final,
    /// and on a real 7:25 meeting that was 123 seconds of an app that looked
    /// frozen — with the audio, which is the part that cannot be recreated,
    /// already safely closed on disk within seconds of the button press.
    ///
    /// A recorder that appears hung after a meeting is one the user force-quits,
    /// and force-quitting is the thing that actually loses data. So the recorder
    /// goes idle as soon as the audio is durable and the session is on disk, and
    /// this reports the transcript work that is still running behind it.
    public private(set) var isFinalisingTranscript = false {
        didSet { updateDeepTranscriptHold() }
    }
    /// Which side was sounding at each moment of the recording that is running, or ran last.
    private let liveSides = OSAllocatedUnfairLock(initialState: WhoSpoke())

    /// Who said each of these lines of the live text.
    public func liveSpeakers(of segments: [TranscriptSegment]) -> [Speaker] {
        let sides = liveSides.withLock { $0 }
        return sides.speakers(segments.map { ($0.startMediaTime, $0.endMediaTime) })
    }

    /// The live text with its sides, where there were two. A promise is then yours or somebody
    /// else's from the start, also when nobody listens to the recording a second time.
    private func withSides(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        let speakers = liveSpeakers(of: segments)
        guard segments.allSatisfy({ $0.source == .mixed }), speakers.contains(.you), speakers.contains(.others) else { return segments }
        return zip(segments, speakers).map { segment, speaker in
            var segment = segment
            switch speaker { case .you: segment.source = .microphone; case .others: segment.source = .systemAudio; case .unattributed: break }
            return segment
        }
    }

    /// What the finalisation is doing, for the UI to show verbatim.
    public private(set) var finalisingDescription: String?
    /// The session being finalised, so a sessions list can mark the right row.
    public private(set) var finalisingSessionID: UUID?

    public let settings: Settings
    public let permissions: Permissions
    // Both follow the folder recordings are saved in, which the user can move
    // to an external disk, so neither can be a `let`.
    public private(set) var diskGuard: DiskGuard
    public private(set) var store: SessionStore
    /// Live transcription, driven by this engine's lifecycle. Owned here
    /// rather than by the UI so that starting a recording from the menu bar,
    /// from the window or from the control channel all transcribe identically.
    public let transcription: TranscriptionCoordinator

    #if os(macOS)
    /// Always Listening, which drives this engine rather than duplicating it.
    ///
    /// Owned here so that there is one of it for the same reason there is one
    /// engine: the menu bar, the window and the control channel all have to be
    /// looking at the same armed microphone. Assigned at the end of `init`
    /// because it holds this engine.
    ///
    /// macOS only. The iOS equivalent is a different problem — a phone will not
    /// leave an app holding the microphone indefinitely in the background, and
    /// pretending otherwise would produce a mode that silently stops working
    /// the moment the screen locks.
    public private(set) var alwaysListening: AlwaysListeningController!

    /// Improves finished recordings, and gets out of the way of new ones.
    public private(set) var deepTranscripts: DeepTranscriptRunner?
    /// Old meetings, brought up to date while nobody needs the Mac.
    public private(set) var catchUp: CatchUp?
    /// Whether a meeting is being read, which is not done beside listening.
    @ObservationIgnored public var isReading: () -> Bool = { false }
    /// Whether the Mac is on its charger.
    @ObservationIgnored public var isCharging: () -> Bool = { false }
    #endif

    /// What somebody who wants to read finished meetings needs to know. Plain
    /// callbacks, so that the recorder depends on nothing that reads them.
    @ObservationIgnored public var onMeetingReady: (UUID) -> Void = { _ in }
    /// `true` when a recording needs the whole machine, `false` when it is over.
    @ObservationIgnored public var onBusy: (Bool) -> Void = { _ in }
    @ObservationIgnored public var onDeleted: (UUID) -> Void = { _ in }
    /// The list of recordings has been read, at launch or after it moved.
    @ObservationIgnored public var onRead: () -> Void = {}
    /// Something about a saved recording is different: its name, who is in it, its words.
    @ObservationIgnored public var onChanged: (Session) -> Void = { _ in }
    @ObservationIgnored public var onLibraryMoved: (SessionStore) -> Void = { _ in }

    // MARK: Private

    let log = Logger(subsystem: "com.scribe.app", category: "RecordingEngine")
    private var micCapture: MicCapture?
    private var sink: CaptureSink?

    #if os(iOS)
    /// The standby capture, held only while armed and not recording. Once a
    /// recording starts it becomes `micCapture` — the same object, redirected,
    /// never stopped and restarted — and comes back here when the recording
    /// ends. See `arm()` for why the pipeline must never stop while armed.
    var armedCapture: MicCapture?
    var armedIdleTimer: DispatchSourceTimer?
    var armedTicker: Timer?
    /// Written on the audio thread by the standby handler and read by the
    /// ticker, so the phone and the watch can show that the microphone is
    /// genuinely live rather than merely reported as armed.
    let armedRMS = OSAllocatedUnfairLock<Float>(initialState: 0)
    #endif
    private var uiTimer: Timer?
    /// The background transcript finalisation started by `stop()`, so quitting
    /// and the verification harness can wait for it while nothing else has to.
    private var transcriptFinalisationTask: Task<Void, Never>?
    private var autoStopTimer: DispatchSourceTimer?
    /// The lock *is* the storage rather than a copy kept beside it, because a
    /// copy has to be refreshed at every mutation and one forgotten site puts
    /// the screen-text clock quietly out of step with the recording.
    ///
    /// It has to be readable without the main actor at all: `mediaClock` runs
    /// on ScreenCaptureKit's delivery queue, once per captured frame. Reaching
    /// for `MainActor.assumeIsolated` there is what crashed the app — that
    /// asserts main-actor isolation rather than establishing it, so on a
    /// background queue it can only trap.
    ///
    /// Internal rather than private so the regression test can drive it from
    /// off the main actor, which is the only place the bug was reachable.
    let timelineStorage = OSAllocatedUnfairLock(initialState: RecordingTimeline())
    /// Main-actor view of the timeline. Mutating calls through this read,
    /// modify and write back under the lock.
    private var timeline: RecordingTimeline {
        get { timelineStorage.withLock { $0 } }
        set { timelineStorage.withLock { $0 = newValue } }
    }
    private var pauseCount = 0
    private var sessionDirectory: URL?
    /// The limit the currently-armed auto-stop timer was built for, so a
    /// mid-recording change to the setting can be detected and rescheduled.
    private var scheduledLimit: TimeInterval?
    private var recovery: SessionRecovery
    private var isRestartingMic = false

    #if os(macOS)
    private var systemTap: SystemAudioTap?
    /// Runs only while a recording asked for it. `nil` on an OS without a
    /// speech recogniser, which reads the same as "the far end is not
    /// talking" and leaves Always Listening judging on the microphone alone.
    private var systemSpeechWatch: (any SystemSpeechWatching)?
    /// The asynchronous shutdown of the watch, so the work that follows a
    /// conversation can wait for it. See `awaitSystemSpeechWatchTeardown`.
    private var systemSpeechTeardown: Task<Void, Never>?
    private var tapChannelCount = 2
    private var idleSleepToken: NSObjectProtocol?
    private var controlChannel: ControlChannel?
    private var sleepObservers: [NSObjectProtocol] = []
    private var inputDeviceListener: AudioObjectPropertyListenerBlock?
    #else
    /// The `AVAudioSession` and the three things the system can do to it.
    public let audioSession = AudioSessionController()
    /// Media time at which the current interruption began, if one is open.
    private var openInterruptionStart: TimeInterval?
    /// Foreground/background observers, so `removeSystemObservers` can undo
    /// exactly what `observeAppLifecycle` installed.
    private var lifecycleObservers: [NSObjectProtocol] = []
    /// Background task held while a recording is running, so the few seconds
    /// between the app being backgrounded and the `audio` mode taking over do
    /// not land mid-write. Without it a stop that happens as the user swipes
    /// away can be suspended before the stitch completes.
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    /// - Parameter support: where to keep what can be made again. Given by anything that is not
    ///   the real app, or it would write over what belongs to the user.
    public init(settings: Settings = .shared,
                store: SessionStore = SessionStore(),
                support: URL? = nil) {
        self.settings = settings
        self.store = store
        transcriptIndexStore = TranscriptIndexStore(url: support?.appendingPathComponent("transcript-index.json"))
        self.transcription = TranscriptionCoordinator(settings: settings)
        self.permissions = Permissions()
        self.diskGuard = DiskGuard(directory: store.root,
                                   warningBytes: settings.diskWarningBytes,
                                   criticalBytes: settings.diskCriticalBytes)
        self.recovery = SessionRecovery(store: store)
        self.sessions = []
        #if os(macOS)
        self.inputDevices = AudioDevices.inputDevices()
        #endif
        self.permissions.refreshMicrophone()

        diskGuard.onCritical = { [weak self] in
            self?.handleDiskCritical()
        }
        diskGuard.startMonitoring()

        // Taps, aggregate devices and locale reservations all outlive this
        // process, so the kill paths that AppKit does not see have to be
        // covered too. Installed before anything can create those objects.
        let coordinator = transcription
        ProcessTeardown.install { await coordinator.releaseAllReservations() }

        #if os(macOS)
        observePowerNotifications()
        observeInputDeviceChanges()

        // Before the control channel, which reports this mode's state and
        // writes its first status the moment it starts. Not armed by
        // construction: `restoreIfEnabled()` is called once the interface
        // exists, so no constructor ever opens a microphone.
        alwaysListening = AlwaysListeningController(engine: self, settings: settings)

        deepTranscripts = DeepTranscriptRunner(
            store: store,
            models: FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Scribe/Models", isDirectory: true),
            onReplaced: { [weak self] in self?.upsert($0) })
        deepTranscripts?.onSettled = { [weak self] in
            self?.onMeetingReady($0)
            self?.catchUp?.settled($0)
        }
        // A summary of what was heard live is worth having until then. It is made again when
        // there are better words.
        deepTranscripts?.onPostponed = { [weak self] in self?.onMeetingReady($0) }
        catchUp = CatchUp(isFree: { [weak self] in
            // Ten minutes without a key or the mouse.
            self?.isCharging() == true && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) >= 600
        }, isBusy: { [weak self] in
            guard let self, let runner = self.deepTranscripts else { return true }
            return self.state != .idle || runner.isWorking || !runner.pending.isEmpty || self.isReading()
        }, start: { [weak self] in self?.deepTranscripts?.enqueue($0, asked: true) })

        let channel = ControlChannel(engine: self, directory: store.root)
        channel.startIfEnabled()
        controlChannel = channel
        #else
        observeAudioSession()
        observeAppLifecycle()
        #endif

        // A recording interrupted by a crash or a power cut leaves segments
        // with no joined track beside them. Finding them is cheap — a
        // directory listing per session — so it happens on every launch.
        scanForRecoverableSessions()

        reloadSessions()
    }

    #if os(macOS)
    /// True when the app is being driven by the scripted control channel.
    public var isRemoteControlEnabled: Bool { controlChannel?.isEnabled ?? false }
    #else
    public var isRemoteControlEnabled: Bool { false }
    #endif

    // MARK: - Public control

    #if os(macOS)
    public func refreshInputDevices() {
        inputDevices = AudioDevices.inputDevices()
    }
    #endif

    /// Moves the engine to the recordings folder the user has just chosen.
    ///
    /// Only where the *next* recording is written. Files already on disk are
    /// not touched: moving them is a separate, explicit choice, because on an
    /// external disk it is a copy of every meeting ever recorded and the user
    /// should be the one to ask for it.
    ///
    /// Refuses while a recording is running. Segments are being written into
    /// the old folder at that moment, and changing the destination underneath
    /// them would cost the meeting — which is the one outcome this app exists
    /// to prevent.
    @discardableResult
    public func adoptStorageLocation() -> Bool {
        guard !state.isActive else { return false }
        let root = settings.effectiveRecordingsDirectory
        guard root != store.root else { return true }

        store = SessionStore(root: root)
        recovery = SessionRecovery(store: store)

        diskGuard.stopMonitoring()
        diskGuard = DiskGuard(directory: root,
                              warningBytes: settings.diskWarningBytes,
                              criticalBytes: settings.diskCriticalBytes)
        diskGuard.onCritical = { [weak self] in
            self?.handleDiskCritical()
        }
        diskGuard.startMonitoring()

        #if os(macOS)
        // The old channel is watching a directory that is no longer the one
        // recordings go to, so it has to stop rather than merely be replaced.
        controlChannel?.stop()
        deepTranscripts?.adopt(store)
        onLibraryMoved(store)
        let channel = ControlChannel(engine: self, directory: root)
        channel.startIfEnabled()
        controlChannel = channel
        #endif

        log.notice("recordings are now saved in \(root.path, privacy: .public)")
        reloadSessions()
        scanForRecoverableSessions(announce: false)
        return true
    }

    /// Re-reads the recordings folder, off the main thread.
    ///
    /// `loadAll()` is one synchronous read per session. That is 0.01 s on an
    /// idle machine, and it was measured at over ten minutes on this one while
    /// the volume sat in swap with a concurrent Xcode build running — during
    /// which the app had no window, no error and no way to be quit, because the
    /// read was happening on the main thread inside `init`. Nothing here is
    /// urgent enough to be worth a frozen app, so the list arrives when it
    /// arrives.
    public func reloadSessions() {
        guard !isReloadingSessions else { return }
        isReloadingSessions = true
        let store = self.store, before = sessions, version = sessionsVersion
        let startedAt = Date()
        Task { [weak self] in
            let (loaded, isSame) = await Task.detached(priority: .userInitiated) {
                let loaded = store.loadAll(), known = Set(loaded.map(\.id))
                return (loaded, loaded == before.filter { known.contains($0.id) })
            }.value
            guard let self else { return }
            self.isReloadingSessions = false
            let isFirst = !self.hasReadSessionsFolder
            if isFirst { self.hasReadSessionsFolder = true }
            // Every page that shows a meeting is drawn again when this list is replaced, so
            // it is not replaced with the same one. That was done at each visit to Meetings.
            let isChanged = isFirst || !isSame || version != self.sessionsVersion
            if isChanged {
                // Anything that appeared while the read was in flight was written
                // after the listing was taken, so it survives it.
                let known = Set(loaded.map(\.id))
                let newer = self.sessions.filter { !known.contains($0.id) }
                self.sessions = newer.isEmpty ? loaded : (loaded + newer).sorted { $0.createdAt > $1.createdAt }
                self.onRead()
            }
            self.log.notice("""
                reloadSessions: \(self.sessions.count, privacy: .public) session(s) in \
                \(String(format: "%.2f", Date().timeIntervalSince(startedAt)), privacy: .public)s, \
                \(isChanged ? "changed" : "the same", privacy: .public)
                """)
        }
    }

    /// Whether a read of the recordings folder is in flight.
    ///
    /// Public because the interface has to be able to say "still reading"
    /// rather than "you have nothing". `sessions` is empty for the whole
    /// duration of the read, and on this machine that read has been measured
    /// at over ten minutes with the volume in swap — during which the pane
    /// confidently told the user their library was empty. An empty list and an
    /// unfinished one look identical from the outside, so the difference has to
    /// be published rather than inferred.
    public private(set) var isReloadingSessions = false

    /// Whether the folder has been read to completion at least once.
    ///
    /// Needed as well as `isReloadingSessions`, because the window is built
    /// before the first read is asked for. In that gap both `sessions.isEmpty`
    /// and `!isReloadingSessions` hold, which is indistinguishable from a
    /// finished read of an empty folder unless this is recorded.
    public private(set) var hasReadSessionsFolder = false

    /// Puts one session into the list without reading the disk.
    ///
    /// For the paths that just wrote the session they are about to show. They
    /// already hold it, so re-reading all 47 of them to learn about the one
    /// already in hand is work with no product — and on the stop path it was
    /// the work the user was waiting on. Three `sample` runs during a real
    /// 442 s meeting put the main thread in the same `read()` syscall inside
    /// `loadAll()` every time, while the recorder sat in `.stopping` for 121 s.
    ///
    /// The same read costs 0.01 s at launch, so the file sizes are not the
    /// problem: 47 `session.json` come to under 400 KB. What differs at stop is
    /// the machine. The app is a gigabyte in by then, the transcriber holds its
    /// models, and with the volume in swap those pages are no longer cached —
    /// so every one of them is a fresh read from a disk that is already
    /// thrashing. Deferring the read to a background actor would have unblocked
    /// the recorder but left the same reads to make; not making them is both
    /// smaller and constant in the number of sessions, which matters because
    /// that number only grows.
    ///
    /// Newest-first, the order `loadAll()` returns, so a later refresh from
    /// disk agrees with what is already on screen.
    private func upsert(_ session: Session) {
        sessions.removeAll { $0.id == session.id }
        let next = sessions.firstIndex { $0.createdAt < session.createdAt }
        sessions.insert(session, at: next ?? sessions.endIndex)
        onChanged(session)
    }

    /// Time spent paused, i.e. wall time minus recorded time.
    public var pausedDuration: TimeInterval {
        max(0, wallElapsed - mediaElapsed)
    }

    /// Changing the limit has to reschedule the pending timer, otherwise the
    /// old deadline still fires. Setting it mid-recording is deliberately
    /// allowed: deciding "actually, stop in ten minutes" partway through a
    /// meeting is the main reason to have a timer at all.
    public func setAutoStop(_ seconds: TimeInterval?) {
        settings.autoStopAfter = seconds
        if state == .recording {
            scheduleAutoStop()
        } else if state == .idle {
            remaining = nil
        }
    }

    /// How a particular recording differs from the one the settings describe.
    ///
    /// Always Listening needs a recording that is microphone-only, untranscribed
    /// while it runs, tagged as automatic, begun slightly in the past and
    /// refused earlier than usual when the disk is tight. Every one of those is
    /// a property of *this* recording rather than a preference, so none of them
    /// belongs in `Settings` — a user who armed the mode has not asked for
    /// their manual recordings to become microphone-only too.
    public struct StartOptions: Sendable {

        /// Recorded into the session, and the only thing that makes a recording
        /// eligible for automatic deletion.
        public var origin: Session.Origin = .manual

        /// Capture the microphone alone, whatever the system-audio setting
        /// says.
        public var microphoneOnly = false

        /// Skip the mixed track.
        ///
        /// Only ever set alongside `microphoneOnly`, where the mix would be a
        /// second copy of the one source feeding it — the same reasoning that
        /// already keeps iOS from writing one. It exactly halves the bytes
        /// such a recording writes.
        public var skipMixedTrack = false

        /// Write the mix and nothing else, keeping both sources in the capture.
        ///
        /// The opposite trade to `skipMixedTrack`, and the one Always Listening
        /// wants: both the microphone and the system audio are captured and
        /// mixed, but only the mix is written. The per-source tracks are a
        /// safety net for a recording somebody is sitting and making
        /// deliberately, and for a mode that runs all day their cost is the
        /// wrong side of the trade — measured on this machine's own recordings,
        /// the mix is 46 MB an hour against 121 MB for all three, so keeping
        /// them nearly triples a bill that is already the binding constraint on
        /// how long this mode can retain anything.
        ///
        /// Nothing needs them here. `Session.primaryTrack` plays the mix, and
        /// `Settings.transcriptionSource` defaults to the mix, so the two
        /// things a conversation exists for both read the track that is kept.
        public var mixedTrackOnly = false

        /// Overrides `Settings.liveTranscriptionEnabled` for this recording.
        public var liveTranscription: Bool?

        /// Refuse to start with less than this much free space, over and above
        /// the disk guard's own thresholds.
        public var minimumFreeBytes: Int64?

        /// Audio to write ahead of the first live frame: mono Float at
        /// `AudioFormats.sampleRate`, oldest first.
        public var preRoll: [Float] = []

        /// Watch system audio for speech for the life of this recording, so
        /// the caller can ask whether the computer is playing speech rather
        /// than merely making noise.
        ///
        /// A property of this recording rather than a setting, and off by
        /// default, because it is only Always Listening that has a question to
        /// ask: it needs to know whether the far end of a call is still
        /// talking before it decides a conversation is over. A manual recording
        /// runs until the user stops it and has nothing to decide.
        ///
        /// That scoping is also what keeps the cost bounded. The recognition
        /// graph exists for the duration of one conversation, which is a small
        /// fraction of an armed day; nothing runs while the mode is merely
        /// listening.
        public var watchSystemSpeech = false

        public init() {}
    }

    /// Raw microphone RMS from the mixer, unsmoothed.
    ///
    /// `micLevel` is smoothed and scaled for a level meter, which makes it a
    /// poor thing to threshold: the decay term alone would hold a conversation
    /// open for a second after the room went quiet. This is the number the
    /// mixer actually measured.
    public var currentMicRMS: Float { sink?.mixer.currentLevels.micRMS ?? 0 }

    /// How long it has recorded, for somebody who asks. `mediaElapsed` tells everybody who ever
    /// read it ten times a second.
    public var elapsedNow: TimeInterval { state == .idle ? mediaElapsed : timeline.mediaElapsed() }

    /// Both sides at this moment, as they are and not slowed down for a meter.
    public var currentRMS: (you: Float, others: Float) { sink.map { ($0.mixer.currentLevels.micRMS, $0.mixer.currentLevels.systemRMS) } ?? (0, 0) }

    #if os(macOS)
    /// Whether the computer has played speech since this was last asked,
    /// clearing the flag.
    ///
    /// Consuming rather than sampling. The caller polls this ten times a
    /// second against a gap measured in tens of seconds, and results arrive
    /// in bursts, so a sampled read could land between two bursts and close a
    /// conversation while somebody was still talking. Erring towards
    /// noticing costs at most one extra tick of a 25 s gap.
    ///
    /// `false` when nothing is watching — no tap, no recogniser on this OS,
    /// or a recording that did not ask for one — which correctly reads as "the
    /// microphone is the only thing that can hold this conversation open".
    public func takeSystemSpeechObserved() -> Bool {
        let observed = systemSpeechWatch?.takeSpeechObserved() ?? false
        if let watch = systemSpeechWatch {
            systemSpeechResults = watch.resultCount
            systemSpeechDetections = watch.speechResultCount
            if systemSpeechWatchError == nil, let failure = watch.lastFailure {
                systemSpeechWatchError = failure
            }
        }
        return observed
    }

    /// Whether a speech watch is actually running over system audio now.
    public var isWatchingSystemSpeech: Bool { systemSpeechWatch != nil }

    /// Waits for the speech watch to be completely torn down.
    ///
    /// For the one caller that must not overlap with it: the whisper
    /// transcription that runs as soon as a conversation ends. Two model graphs
    /// on the GPU at once is not something to find out about from a crash
    /// report, and one was seen twice during testing — a segfault inside
    /// `ggml_backend_sched_split_graph` under `whisper_lang_auto_detect`, on the
    /// path that starts moments after the analyzer is dismissed.
    ///
    /// Whether that overlap caused it is not established: the same signature
    /// appears in this app's crash history from before any of this existed, and
    /// whisper's Metal teardown aborts on process exit for its own reasons too.
    /// But there is no reason to run them concurrently, the ordering is free,
    /// and the transcription is deliberately not urgent — it waits for a quiet
    /// spell anyway.
    public func awaitSystemSpeechWatchTeardown() async {
        await systemSpeechTeardown?.value
        systemSpeechTeardown = nil
    }
    #endif

    /// What the running recording was started with, so that `stop()` describes
    /// the recording that happened rather than the one the settings would
    /// produce now.
    private var startOptions = StartOptions()

    /// One-click behaviour for the menu bar: start if idle, otherwise pause or
    /// resume.
    public func toggle() {
        switch state {
        case .idle: start()
        case .recording: pause()
        case .paused: resume()
        case .stopping: break
        }
    }

    /// Starts recording, first obtaining the microphone grant if it has never
    /// been asked for. Requesting is asynchronous and shows a system prompt, so
    /// this returns immediately and recording begins once the user answers.
    public func start() {
        start(options: StartOptions())
    }

    public func start(options: StartOptions) {
        guard state.canStart else { return }
        lastError = nil
        statusMessage = nil
        startOptions = options

        if settings.micEnabled, Permissions.microphoneStatus() == .notDetermined {
            statusMessage = "Waiting for microphone permission…"
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.permissions.requestMicrophone()
                self.statusMessage = nil
                self.beginRecording()
            }
            return
        }
        beginRecording()
    }

    private func beginRecording() {
        guard state.canStart else { return }

        if settings.micEnabled, Permissions.microphoneStatus() == .denied {
            #if os(macOS)
            lastError = "Microphone access is denied. Grant it in System Settings > "
                      + "Privacy & Security > Microphone, or turn the microphone off "
                      + "to record system audio only."
            #else
            // No "or record system audio only" escape hatch on iOS: the
            // microphone is the only source there is.
            lastError = "Microphone access is denied. Grant it in Settings > "
                      + "Privacy & Security > Microphone."
            #endif
            return
        }

        diskGuard.updateThresholds(warning: settings.diskWarningBytes,
                                   critical: settings.diskCriticalBytes)
        diskGuard.refresh()
        if diskGuard.level == .critical {
            lastError = "Not enough free disk space to start recording "
                      + "(\(diskGuard.formattedAvailable) available)."
            return
        }
        if let floor = startOptions.minimumFreeBytes, diskGuard.availableBytes < floor {
            lastError = "Not enough free disk space for automatic recording — "
                      + "\(diskGuard.formattedAvailable) free, and this needs "
                      + ByteCountFormatter.string(fromByteCount: floor, countStyle: .file)
                      + ". You can still record manually."
            return
        }

        // Named from the calendar before anything is written, so the folder is
        // right from the first save rather than being renamed underneath a user
        // who is already looking at the list. Never blocks and never prompts:
        // if the calendar has nothing to say, or has not been granted, the
        // clock-based name stands.
        var calendarTitle: String?
        if settings.calendarNaming, startOptions.origin != .alwaysListening {
            calendarTitle = calendarTitles.title(at: Date())
        }
        var session = Session(title: calendarTitle,
                              timerLimit: settings.autoStopAfter,
                              captureProfile: currentCaptureProfile,
                              origin: startOptions.origin,
                              titleSource: calendarTitle == nil ? .automatic : .calendar)
        if calendarTitle != nil {
            let invited = calendarTitles.invited(at: Date())
            if !invited.isEmpty { session.invited = invited }
        }
        do {
            try store.createDirectory(for: session.id)
        } catch {
            lastError = "Could not create the session folder: \(error.localizedDescription)"
            return
        }
        let directory = store.directory(for: session.id)
        sessionDirectory = directory
        currentSession = session

        // Mute is per-recording. Carrying it over would mean a user who muted
        // themselves at the end of one meeting starts the next one silently
        // not recording their own voice, which is the exact failure this
        // feature is supposed to make visible rather than cause.
        resetMicrophoneState()
        trackNotice = nil
        #if os(macOS)
        trackHealth = TrackHealth(expectsOthers: settings.systemAudioEnabled && !startOptions.microphoneOnly)
        #else
        trackHealth = TrackHealth(expectsOthers: false)
        #endif

        #if os(iOS)
        interruptions = []
        openInterruptionStart = nil
        awaitingManualResume = false
        audioSession.acknowledgeManualResume()
        #endif

        // Stereo is what a global tap delivers on this hardware. The mixer and
        // the system-audio track are built for that, and both fold or spread
        // channels if a future output device reports something else, so a
        // mismatch degrades rather than failing.
        let tapChannels = 2
        #if os(macOS)
        let wantsSystemAudio = settings.systemAudioEnabled && !startOptions.microphoneOnly
        let tap: SystemAudioTap? = wantsSystemAudio ? SystemAudioTap() : nil
        #endif

        // The mixer runs on iOS too, even with only one source feeding it: it
        // is what computes the level meter, and it is the only thing that does.
        let mixer = AudioMixer(systemChannels: tapChannels)
        mixer.micGain = settings.micGain
        mixer.systemGain = settings.systemAudioGain

        let segmentSeconds = max(10, settings.segmentDuration)
        let bitRate = settings.bitRatePerSource
        // Hoisted out of the `do` below because the asynchronous start at the
        // end of this function has to agree with the feed that was armed
        // inside it. Reading the settings twice would let an override apply to
        // the ring and not to the recogniser.
        let transcribing = startOptions.liveTranscription ?? settings.liveTranscriptionEnabled
        let transcriptionSource: AudioSource =
            startOptions.skipMixedTrack && settings.transcriptionSource == .mixed
                ? .microphone
                : settings.transcriptionSource
        do {
            // `mixedTrackOnly` suppresses the writers, not the capture: both
            // sources still feed the mixer, so the mix contains everything and
            // the level meters still see each source separately.
            let micRecorder = settings.micEnabled && !startOptions.mixedTrackOnly
                ? try SegmentedRecorder(directory: directory, source: .microphone,
                                        channels: 1, segmentSeconds: segmentSeconds,
                                        bitRatePerChannel: bitRate)
                : nil
            #if os(macOS)
            let systemRecorder = wantsSystemAudio && !startOptions.mixedTrackOnly
                ? try SegmentedRecorder(directory: directory, source: .systemAudio,
                                        channels: tapChannels, segmentSeconds: segmentSeconds,
                                        bitRatePerChannel: bitRate)
                : nil
            let mixedRecorder = startOptions.skipMixedTrack
                ? nil
                : try SegmentedRecorder(directory: directory, source: .mixed,
                                        channels: 2, segmentSeconds: segmentSeconds,
                                        bitRatePerChannel: bitRate)
            #else
            // Only the microphone writer on iOS. A "mixed" track with exactly
            // one source in it would be a second copy of the same audio, at
            // twice the disk and twice the encode cost, describing a mix that
            // never happened — and it would make an AirDropped session look
            // like a Mac recording whose system-audio track had gone missing.
            // `Session.captureProfile` records the intent instead.
            let systemRecorder: SegmentedRecorder? = nil
            let mixedRecorder: SegmentedRecorder? = nil
            #endif

            let sink = CaptureSink(mixer: mixer,
                                   micRecorder: micRecorder,
                                   systemRecorder: systemRecorder,
                                   mixedRecorder: mixedRecorder)
            // Stays shut until every source is live and the timeline has
            // started. Creating the tap's aggregate device takes a couple of
            // seconds, and opening the gate first let the microphone record
            // ~2.8 s that the timeline knew nothing about, leaving the
            // per-source tracks longer than the mix.
            sink.writesEnabled = false
            self.sink = sink

            // Arming the transcription ring here, synchronously, rather than
            // inside the async start below: model loading and asset checks
            // take long enough that the first words of a meeting would
            // otherwise be captured to disk but never transcribed.
            let coordinator = transcription
            if transcribing { coordinator.armFeed() }
            let feedsFrom: @Sendable (AudioSource) -> Bool = { source in
                transcribing && source == transcriptionSource
            }

            // Mixed output: the file the user plays back.
            let mixedFeedsTranscription = feedsFrom(.mixed)
            mixer.onMixedFrames = { samples, frames, channels in
                guard sink.writesEnabled else { return }
                sink.mixedRecorder?.write(samples, frames: frames, channels: channels)
            }
            if mixedFeedsTranscription {
                let sides = liveSides
                sides.withLock { $0 = WhoSpoke() }
                mixer.onSides = { you, others in
                    guard sink.writesEnabled else { return }
                    sides.withLock { $0.add(you: you, others: others) }
                }
                mixer.onFramesForListening = { samples, frames, channels in
                    guard sink.writesEnabled else { return }
                    coordinator.consumeCaptureFrames(samples, frames: frames, channels: channels)
                }
            }

            if settings.micEnabled {
                // Remembered rather than recomputed, so a capture rebuilt
                // mid-recording feeds the recogniser exactly what the recording
                // was started with. Deriving it from the settings again at
                // rebuild time silently changed the routing of any recording
                // whose start options had overridden them.
                micFeedsTranscription = feedsFrom(.microphone)
                let micHandler = Self.micHandler(sink: sink,
                                                 feedsTranscription: micFeedsTranscription,
                                                 coordinator: coordinator)

                #if os(iOS)
                // Armed standby, if the user turned it on, hands over a capture
                // that is already running. That is the whole point: the phone is
                // very likely backgrounded right now, because the start came
                // from the wrist, and iOS would refuse a cold start here.
                if let adopted = adoptArmedCapture(handler: micHandler) {
                    micCapture = adopted
                } else {
                    let capture = MicCapture()
                    try capture.start(deviceUID: settings.preferredMicDeviceUID,
                                      handler: micHandler)
                    micCapture = capture
                    micCallbacks = 0
                }
                #else
                let capture = MicCapture()
                listen(to: capture)
                try capture.start(deviceUID: settings.preferredMicDeviceUID,
                                  handler: micHandler)
                micCapture = capture
                micCallbacks = 0
                #endif

                // Says "this recording is supposed to have a microphone", which
                // is a different fact from "it has one right now" and is what
                // every later repair attempt is judged against.
                wantsMicCapture = true
                isMicrophoneCaptureLive = true
            }

            #if os(macOS)
            if let tap {
                let systemFeedsTranscription = feedsFrom(.systemAudio)
                // Created here and started below, because building it is
                // synchronous and cheap while preparing its analyzer is neither
                // — and the tap callback has to be installed with the watch
                // already in hand or the closure would have to reach back into
                // main-actor state to find it.
                let watch = startOptions.watchSystemSpeech ? makeSystemSpeechWatch() : nil
                systemSpeechWatch = watch
                try tap.start { samples, frames, channels in
                    sink.mixer.pushSystem(samples, frames: frames, channels: channels)
                    guard sink.writesEnabled else { return }
                    sink.systemRecorder?.write(samples, frames: frames, channels: channels)
                    // Behind the write gate deliberately: the watch should see
                    // exactly the audio that is going into the recording, so a
                    // paused conversation is not held open by sound nobody is
                    // keeping.
                    watch?.append(samples, frames: frames, channels: channels)
                    if systemFeedsTranscription {
                        coordinator.consumeCaptureFrames(samples, frames: frames, channels: channels)
                    }
                }
                tapChannelCount = tap.channelCount
                systemTap = tap
                systemAudioActive = true
            }
            #endif

            mixer.start()
        } catch {
            lastError = error.localizedDescription
            log.error("start failed: \(error.localizedDescription)")
            teardownCapture()
            // Do not leave a stub session folder of empty containers behind.
            try? FileManager.default.removeItem(at: directory)
            currentSession = nil
            sessionDirectory = nil
            sink = nil
            return
        }

        writePreRoll(startOptions.preRoll)
        timeline = RecordingTimeline()
        timeline.start()
        sink?.writesEnabled = true      // all sources live: open the gate
        pauseCount = 0
        state = .recording

        beginIdleSleepPrevention()
        startUITimer()
        scheduleAutoStop()
        beginWatchingForMeetingEnd()
        beginScreenTextCapture()
        persistCurrentSession()

        #if os(iOS)
        inputRouteDescription = AudioSessionController.describeCurrentRoute()
        #endif

        if transcribing {
            Task { [transcription] in
                await transcription.start(source: transcriptionSource)
            }
        }

        #if os(macOS)
        // Preparing the analyzer checks assets and can download them, so it is
        // not something to hold the start of a recording behind. Audio written
        // before it is ready is simply not examined, which costs nothing: the
        // conversation has only just opened because the microphone heard
        // speech, so the split gap is nowhere near expiring.
        if let watch = systemSpeechWatch {
            Task { [weak self] in
                do {
                    try await watch.start()
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        // Reported rather than escalated. The recording is
                        // fine; only the ability to notice that the far end of
                        // a call is talking has been lost, and the fallback is
                        // the microphone-only behaviour that shipped before.
                        self.systemSpeechWatchError = error.localizedDescription
                        self.log.error("""
                            system speech watch failed to start: \
                            \(error.localizedDescription, privacy: .public)
                            """)
                    }
                }
            }
        }

        // A tap that creates successfully but never fires is the fingerprint of
        // a silent TCC denial, so check shortly after starting.
        if systemAudioActive {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.checkTapIsDelivering()
            }
        }
        #endif
    }

    /// Writes audio captured before the recording started, ahead of the first
    /// live frame.
    ///
    /// Called with the write gate still shut, which is what puts it first: the
    /// capture callbacks are already running by this point and are being
    /// dropped by `writesEnabled`, and `SegmentedRecorder` writes in order on
    /// its own queue. Opening the gate first would interleave the pre-roll with
    /// live audio and produce a scrambled couple of seconds.
    ///
    /// The samples are mono and are handed over as mono; the writer folds one
    /// channel across however many the track has. The pre-roll is therefore
    /// absent from `timeline`, which counts from `start()` — harmless, because
    /// `stop()` takes the session's duration from the finished track.
    private func writePreRoll(_ samples: [Float]) {
        guard !samples.isEmpty, let sink else { return }
        let frames = samples.count
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            sink.micRecorder?.write(base, frames: frames, channels: 1)
            sink.mixedRecorder?.write(base, frames: frames, channels: 1)
        }
        let seconds = String(format: "%.2f", Double(frames) / AudioFormats.sampleRate)
        log.info("wrote \(seconds, privacy: .public)s of pre-roll")
    }

    /// What this recording is set up to capture, recorded into the session so
    /// a missing track can be read as a decision rather than a fault.
    ///
    /// Derived from `startOptions` as well as the settings, so that a recording
    /// started microphone-only is still described that way at `stop()` even if
    /// system audio is switched on in the meantime.
    private var currentCaptureProfile: Session.CaptureProfile {
        #if os(macOS)
        let systemAudio = settings.systemAudioEnabled && !startOptions.microphoneOnly
        if settings.micEnabled && systemAudio { return .microphoneAndSystemAudio }
        if systemAudio { return .systemAudioOnly }
        return .microphoneOnlyByChoice
        #else
        return .microphoneOnly
        #endif
    }

    public func pause(auto: Bool = false) {
        guard state.canPause else { return }
        // Deliberately does NOT tear down the engine, tap or aggregate device.
        // Only writing stops, so resume is instant and glitch-free.
        sink?.writesEnabled = false
        sink?.mixer.setPaused(true)
        // The transcript's media timeline has to pause with the recording's,
        // or every timestamp after the first pause would be wrong by the
        // length of that pause.
        transcription.setPaused(true)
        timeline.pause()
        // The auto-stop timer is a *media*-time budget scheduled against the
        // wall clock, so it has to be cancelled here and rescheduled on resume.
        // Leaving it armed would fire it early by exactly the pause duration.
        cancelAutoStop()
        // A paused recording must not be reading the screen. Pausing is how a
        // user says "not this bit", and whatever they do next is the reason.
        screenTextRecorder?.setSuspended(true)
        pauseCount += 1
        state = .paused
        if !auto { statusMessage = nil }
        persistCurrentSession()
    }

    public func resume() {
        guard state.canResume else { return }
        diskGuard.refresh()
        if diskGuard.level == .critical {
            statusMessage = "Still low on disk space (\(diskGuard.formattedAvailable))."
            return
        }
        #if os(iOS)
        // Resuming after an interruption means the session was torn down under
        // us; reactivating and rebuilding the mic engine is what makes the
        // input real again rather than merely reported as running.
        if openInterruptionStart != nil || awaitingManualResume {
            awaitingManualResume = false
            audioSession.acknowledgeManualResume()
            closeOpenInterruption()
            restartMicCapture(reason: "the interruption ended")
        }
        #endif
        timeline.resume()
        sink?.mixer.setPaused(false)
        sink?.writesEnabled = true
        transcription.setPaused(false)
        screenTextRecorder?.setSuspended(false)
        state = .recording
        statusMessage = nil
        scheduleAutoStop()
        persistCurrentSession()
    }

    public func stop() {
        stop(reason: .user)
    }

    public func stop(reason: StopReason) {
        guard state.canStop else { return }
        state = .stopping
        sink?.writesEnabled = false
        timeline.stop()
        cancelAutoStop()
        stopWatchingForMeetingEnd()
        stopUITimer()
        endIdleSleepPrevention()

        let sink = self.sink
        teardownCapture()

        let mediaDuration = timeline.mediaElapsed()
        var session = currentSession ?? Session()
        session.timeline = timeline
        session.duration = mediaDuration
        session.pauseCount = pauseCount
        session.stopReasonDescription = Self.describe(reason)
        session.captureProfile = currentCaptureProfile
        // Belt and braces. `currentSession` already carries this from
        // `beginRecording`, but the `?? Session()` above does not, and a
        // recording that lost its origin would be an automatic recording that
        // never gets cleaned up — or, far worse if the default ever changed,
        // a manual one that does.
        session.origin = startOptions.origin
        // Recorded before the gaps are reset below, and including one still
        // open: a recording stopped while muted has a gap that runs to the end,
        // and saying so is the difference between an explained silence and an
        // apparent fault.
        let gaps = microphoneGapsForSaving
        session.microphoneGaps = gaps.isEmpty ? nil : gaps
        resetMicrophoneState()
        #if os(iOS)
        // Close an interruption that was still open when the recording
        // stopped: `endMediaTime` stays nil, which reads as "it never came
        // back", because it did not.
        if let start = openInterruptionStart {
            interruptions.append(Session.Interruption(
                startMediaTime: start,
                reason: "recording stopped while interrupted"))
            openInterruptionStart = nil
        }
        session.interruptions = interruptions
        #endif

        let keepSegments = settings.keepSegmentsAfterConcat
        let stoppedAt = Date()

        Task { [weak self] in
            var tracks: [Session.Track] = []
            var stitchProblems: [String] = []
            // Order matters only for presentation: mixed first, so it is the
            // primary track the UI plays.
            for (source, recorder) in [(AudioSource.mixed, sink?.mixedRecorder),
                                       (AudioSource.microphone, sink?.micRecorder),
                                       (AudioSource.systemAudio, sink?.systemRecorder)] {
                guard let recorder else { continue }
                if let output = await recorder.finish(keepSegments: keepSegments) {
                    if let stitchError = output.stitchError {
                        stitchProblems.append("\(source.displayName): \(stitchError)")
                    }
                    tracks.append(Session.Track(source: source,
                                                fileName: output.url.lastPathComponent,
                                                duration: output.duration,
                                                sampleRate: output.sampleRate,
                                                channelCount: output.channelCount,
                                                byteCount: output.byteCount,
                                                segmentCount: output.segmentCount))
                }
            }
            session.tracks = tracks
            if let mixed = tracks.first(where: { $0.source == .mixed }), mixed.duration > 0 {
                session.duration = mixed.duration
            }

            // The audio is now durable: every container is closed and every
            // segment joined. That is the part of a recording that cannot be
            // recreated, and from here on nothing can lose it.
            //
            // So the session is saved with the transcript as it currently stands
            // and the recorder is handed back to the user. The transcript is
            // finished afterwards, in the open, and the session is saved again
            // when it lands. Doing it the other way round — which is what this
            // did — meant the audio was safe at 11:24 and the app was still
            // unresponsive at 11:26.
            let audioSafeAfter = Date().timeIntervalSince(stoppedAt)
            var liveTranscript: [TranscriptSegment] = []
            if let self { liveTranscript = self.transcription.segments }
            session.transcript = liveTranscript

            // After the audio, deliberately. Stopping the screen stream and
            // draining a recognition in flight is tens of milliseconds, and it
            // is still tens of milliseconds that the irreplaceable part of the
            // recording is not going to wait for. Entries land in the same save
            // as the transcript below.
            if let screen = await self?.finishScreenTextCapture() {
                session.screenText = screen.entries
                session.screenTextCost = screen.cost
            }

            await MainActor.run {
                guard let self else { return }
                self.log.notice("""
                    stop: audio durable after \
                    \(String(format: "%.1f", audioSafeAfter), privacy: .public)s \
                    (\(tracks.count, privacy: .public) track(s)); \
                    finishing the transcript in the background
                    """)
                do {
                    try self.store.save(session)
                } catch {
                    self.lastError = "Could not save the session: \(error.localizedDescription)"
                }
                self.currentSession = nil
                self.sessionDirectory = nil
                self.sink = nil
                self.state = .idle
                self.mediaElapsed = 0
                self.wallElapsed = 0
                self.remaining = nil
                self.micLevel = 0
                self.systemLevel = 0
                self.systemAudioActive = false
                self.upsert(session)
                #if os(iOS)
                self.awaitingManualResume = false
                self.audioSession.acknowledgeManualResume()
                // Hand the session back so whatever was mixed alongside stops
                // being ducked. Only on a full stop: a pause keeps the session
                // active, which is what makes resume instant.
                //
                // Armed standby is the other exception, and a load-bearing one.
                // Its entire purpose is that the session outlives the recording,
                // so a start from the wrist never has to activate one. Handing
                // the session back here would disarm the mode without saying so.
                if !self.isArmed {
                    AudioSessionController.deactivate()
                }
                #endif
                if !stitchProblems.isEmpty {
                    self.lastError = "Segments were recorded but could not be joined: "
                                   + stitchProblems.joined(separator: "; ")
                                   + ". The individual segment files are intact."
                } else if let holes = session.interruptionSummary {
                    // The same treatment `stitchError` gets: a recording with a
                    // gap in it is still worth keeping, and the user has to be
                    // told where the gap is rather than left to discover it.
                    self.lastError = "The recording was interrupted: " + holes
                                   + ". Everything either side of that was recorded."
                } else if tracks.isEmpty {
                    self.lastError = "Recording produced no audio. "
                                   + "Check the microphone and system-audio permissions."
                } else if case .diskCritical = reason {
                    self.statusMessage = "Stopped: the disk is almost full."
                } else if case .timerElapsed = reason {
                    self.statusMessage = "Stopped: the timer elapsed."
                }
                self.finaliseTranscript(for: session, stoppedAt: stoppedAt)
                #if os(macOS)
                // Last, so that everything Always Listening does in response —
                // discarding a conversation that turned out to be silence,
                // queueing a transcription, reopening the microphone — happens
                // against a recorder that is already idle and a session that is
                // already saved and listed.
                self.alwaysListening.handleFinishedRecording(session)
                #endif
            }
        }
    }

    /// Finishes the transcript of an already-saved session.
    ///
    /// Deliberately not awaited by `stop()`. Everything it does is a refinement
    /// of a session that is already complete and playable on disk: flushing the
    /// recogniser's last results, and replacing romanized Hindustani with native
    /// script. If the app is quit half way through, the session keeps whatever
    /// had landed and the rest can be recovered by re-transcribing it, which is
    /// a strictly better outcome than a user force-quitting an app that looks
    /// hung and taking the audio with it.
    private func finaliseTranscript(for session: Session, stoppedAt: Date) {
        guard transcription.state != .idle else {
            transcriptFinalisationTask = nil
            improveIfWanted(session)
            return
        }
        isFinalisingTranscript = true
        finalisingSessionID = session.id
        finalisingDescription = nil

        transcriptFinalisationTask = Task { [weak self] in
            guard let self else { return }
            // Mirrors the coordinator's own phase into something the UI can
            // show, so "saving" is never the only word the user gets.
            let watcher = Task { @MainActor [weak self] in
                while let self, self.isFinalisingTranscript {
                    if let phase = self.transcription.finishPhase {
                        let pending = self.transcription.finishPendingCorrections
                        self.finalisingDescription = pending > 0 ? "\(pending) \(pending == 1 ? "line" : "lines") to go" : phase.explanation
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            let words = await self.transcription.finish()
            watcher.cancel()

            // Read again rather than carried through the wait. It may have been renamed
            // meanwhile, and it may have been deleted.
            var finished = (try? self.store.load(id: session.id)) ?? session
            finished.transcript = self.withSides(words)
            if FileManager.default.fileExists(atPath: self.store.directory(for: session.id).path) {
                do {
                    try self.store.save(finished)
                } catch {
                    self.lastError = "Could not save the finished transcript: "
                                   + error.localizedDescription
                }
                self.upsert(finished)
            }
            self.isFinalisingTranscript = false
            self.finalisingDescription = nil
            self.finalisingSessionID = nil
            self.transcriptFinalisationTask = nil
            self.improveIfWanted(finished)
            self.log.notice("""
                stop: transcript final after \
                \(String(format: "%.1f", Date().timeIntervalSince(stoppedAt)), privacy: .public)s \
                (\(finished.transcript.count, privacy: .public) segments)
                """)
        }
    }

    /// Says who a voice in a recording belongs to.
    public func namePerson(_ personID: String, as name: String, in id: UUID) {
        change(id) { $0.namePerson(personID, as: name) }
    }

    /// The transcript from before the last change, in place of the one there is.
    public func putBackTranscript(of id: UUID) {
        guard id != currentSession?.id || state == .idle else { return }
        do { if let session = try store.putBackTranscript(of: id) { upsert(session) } } catch {
            lastError = "The earlier transcript could not be put back, so nothing was changed: \(error.localizedDescription)"
        }
    }

    /// Changes a saved recording, starting from what is on disk now.
    ///
    /// The way in for everything outside this class. `session.json` has one writer,
    /// so that two parts of the app can never each save their own old copy of it.
    @discardableResult
    public func change(_ id: UUID, _ edit: (inout Session) -> Void) -> Session? {
        guard id != currentSession?.id || state == .idle, var session = try? store.load(id: id) else { return nil }
        let before = session
        edit(&session)
        guard session != before else { return session }
        do {
            try store.save(session)
            upsert(session)
            return session
        } catch {
            lastError = "The change to “\(session.title)” could not be saved: \(error.localizedDescription)"
            return nil
        }
    }

    /// Queues a recording that has just finished for the deep pass.
    private func improveIfWanted(_ session: Session) {
        #if os(macOS)
        if transcription.whisperMissedSome, state == .idle {
            // Reads all of it, and says itself that the meeting is ready.
            Task { await transcribeSession(session.id) }
            return
        }
        guard settings.deepTranscript.covers(session), deepTranscripts?.isAvailable == true else {
            onMeetingReady(session.id)
            return
        }
        deepTranscripts?.enqueue(session.id)
        #endif
    }

    /// Keeps the deep pass out of the way of anything live.
    ///
    /// Hung off the state itself rather than called from `start` and `stop`,
    /// because there are many ways into and out of a recording and missing one
    /// would mean either a machine too busy to record or a queue that never
    /// moves again. Holding is immediate. Releasing waits a turn, since stopping
    /// passes through idle on its way to finishing the transcript.
    private func updateDeepTranscriptHold() {
        #if os(macOS)
        guard state == .idle, !isFinalisingTranscript else {
            deepTranscripts?.hold()
            onBusy(true)
            return
        }
        Task { @MainActor [weak self] in
            guard let self, self.state == .idle, !self.isFinalisingTranscript else { return }
            self.deepTranscripts?.release()
            self.onBusy(false)
        }
        #endif
    }

    /// Waits for a background transcript finalisation to land.
    ///
    /// For the two callers that genuinely cannot proceed without it: quitting,
    /// which must not exit mid-write, and the verification harness, which has to
    /// assert on a finished transcript. Ordinary use never waits.
    public func awaitTranscriptFinalisation() async {
        _ = await transcriptFinalisationTask?.value
    }

    /// Transcribes, or re-transcribes, a recording that is already on disk.
    ///
    /// The same routing runs over file audio as over live audio, so this both
    /// recovers sessions recorded before transcription existed and lets a
    /// transcript be regenerated with a different model or script preference.
    /// Refuses while a recording is running, because the two would fight over
    /// the same locale reservation.
    /// - Parameter separatingSpeakers: transcribe the microphone and
    ///   system-audio files as two passes rather than reading one track, so
    ///   the transcript can be split into "you" and "everyone else". Costs a
    ///   second full pass; see
    ///   `TranscriptionCoordinator.transcribeSessionSeparatingSpeakers`.
    public func transcribeSession(_ id: UUID, separatingSpeakers: Bool = false) async {
        guard state == .idle else {
            lastError = "Stop the current recording before transcribing a saved one."
            return
        }
        guard var session = try? store.load(id: id) else {
            lastError = "That recording could not be loaded from \(store.root.path)."
            log.error("re-transcribe: could not load \(id.uuidString, privacy: .public)")
            return
        }
        let startedAt = Date()
        lastError = nil
        statusMessage = separatingSpeakers
            ? "Transcribing both sides of “\(session.title)” separately…"
            : "Transcribing “\(session.title)”…"
        log.notice("""
            re-transcribe requested for \(id.uuidString, privacy: .public) \
            from \(separatingSpeakers ? "both sides" : self.settings.transcriptionSource.rawValue,
                   privacy: .public)
            """)
        let segments = separatingSpeakers
            ? await transcription.transcribeSessionSeparatingSpeakers(session, store: store)
            : await transcription.transcribeSession(
                session, store: store, preferredSource: settings.transcriptionSource)
        statusMessage = nil
        // Every way out of here says something. This used to return quietly
        // whenever the coordinator happened not to have set an error, which
        // made "it did not run", "it ran and found nothing" and "it worked"
        // look identical from the outside.
        guard !segments.isEmpty else {
            lastError = transcription.lastError
                ?? "Transcribing “\(session.title)” produced no text, and the recogniser "
                 + "gave no reason. Check Console for the com.scribe.app subsystem."
            log.error("""
                re-transcribe produced nothing for \(id.uuidString, privacy: .public) \
                after \(String(format: "%.1f", Date().timeIntervalSince(startedAt)), privacy: .public)s: \
                \(self.lastError ?? "no reason given", privacy: .public)
                """)
            return
        }
        do {
            session = try store.replaceTranscript(of: id, with: segments)
            // Puts the user's corrections back, and has the meeting read again.
            defer { onMeetingReady(id) }
            // The session just written is already in hand, so it goes straight
            // into the list. Re-reading all of them to learn about this one is
            // the work that made a finished transcription look like a hang.
            upsert(session)
            // Says what the pass actually achieved rather than only that it
            // finished. Asking for the two sides apart and getting one of them
            // back — a meeting the user never unmuted in, or a track that
            // decoded to nothing — is a result the user has to be told about,
            // because the transcript that lands looks complete either way.
            let attribution = SpeakerAttribution(session: session, segments: segments)
            statusMessage = "Transcribed \(segments.count) segment(s) from "
                          + "“\(session.title)”."
                          + (separatingSpeakers ? " \(attribution.explanation)" : "")
            log.notice("""
                re-transcribe saved \(segments.count, privacy: .public) segment(s) for \
                \(id.uuidString, privacy: .public) in \
                \(String(format: "%.1f", Date().timeIntervalSince(startedAt)), privacy: .public)s
                """)
        } catch {
            lastError = "Could not save the transcript: \(error.localizedDescription)"
            log.error("""
                re-transcribe could not save \(id.uuidString, privacy: .public): \
                \(error.localizedDescription, privacy: .public)
                """)
        }
    }

    // MARK: Markers

    /// Markers on the recording in progress, for the interface to show.
    public var currentMarkers: [Marker] { currentSession?.markers ?? [] }

    /// Flags the moment the user is currently in.
    ///
    /// The whole feature is one keystroke, so everything about it has to be
    /// cheap and certain: it takes the media clock directly, writes to the
    /// in-flight session, and persists with the same call the rest of the
    /// recording state uses. Nothing here can fail in a way that interrupts a
    /// recording, because a bookmark is never worth risking the audio for.
    @discardableResult
    public func markCurrentMoment(note: String? = nil,
                                  source: Marker.Source = .mac) -> Bool {
        guard state == .recording || state == .paused else {
            lastError = "There is nothing to mark: no recording is running."
            return false
        }
        guard var session = currentSession else { return false }
        let marker = Marker(mediaTime: timeline.mediaElapsed(), note: note, source: source)
        var markers = session.markers ?? []
        // Acknowledged either way. An unacknowledged keystroke in the middle of
        // a meeting is one the user presses again, which is exactly how you get
        // four markers on one moment.
        let added = Markers.insert(marker, into: &markers)
        guard added else {
            statusMessage = "That moment is already marked "
                + "(\(Markers.timecode(marker.mediaTime)))."
            return false
        }
        session.markers = markers
        currentSession = session
        persistCurrentSession()
        statusMessage = "Marked \(Markers.timecode(marker.mediaTime)) "
            + "— \(markers.count) marker(s) in this recording."
        log.notice("marker at \(Int(marker.mediaTime), privacy: .public)s from \(source.rawValue, privacy: .public)")
        return added
    }

    /// Adds a marker to a saved recording, or removes one.
    ///
    /// The add path is what a watch delivering a marker after the fact will
    /// use, which is why it takes a media time rather than reading the clock.
    @discardableResult
    public func addMarker(to id: UUID,
                          at mediaTime: TimeInterval,
                          note: String? = nil,
                          source: Marker.Source = .mac) -> Bool {
        guard var session = try? store.load(id: id) else { return false }
        var markers = session.markers ?? []
        guard Markers.insert(Marker(mediaTime: mediaTime, note: note, source: source),
                             into: &markers) else { return false }
        session.markers = markers
        try? store.save(session)
        upsert(session)
        return true
    }

    public func removeMarker(_ markerID: UUID, from id: UUID) {
        guard var session = try? store.load(id: id) else { return }
        session.markers = (session.markers ?? []).filter { $0.id != markerID }
        try? store.save(session)
        upsert(session)
    }

    // MARK: Search

    private var transcriptIndex = TranscriptIndex()
    @ObservationIgnored private let transcriptIndexStore: TranscriptIndexStore
    /// The `sessionsVersion` that is in the index. `nil` until it has been read from disk.
    @ObservationIgnored private var indexedVersion: Int?
    @ObservationIgnored private var indexing: Task<Void, Never>?

    /// How much text is searchable, for the search pane to say so plainly.
    public var searchIndexSummary: (sessions: Int, lines: Int) {
        (transcriptIndex.sessionCount, transcriptIndex.lineCount)
    }

    /// Brings the index up to date with the sessions already in memory.
    ///
    /// Takes no file-system pass of its own and never touches a recording:
    /// `sessions` has been loaded anyway, and only the transcripts inside it
    /// are read. That is what keeps search away from the evicted audio.
    ///
    /// Away from the main thread, all of it. For a library of a hundred meetings this is
    /// half a second of reading, hashing and writing, and it used to be half a second in
    /// which the window did not answer.
    public func refreshSearchIndex() async {
        // One after another, so that two of them never start from the same old index.
        let before = indexing
        let work = Task { [weak self] in
            await before?.value
            guard let self, self.indexedVersion != self.sessionsVersion else { return }
            let sessions = self.sessions, version = self.sessionsVersion, store = self.transcriptIndexStore
            let known = self.indexedVersion == nil ? nil : self.transcriptIndex
            let (index, changed) = await Task.detached(priority: .userInitiated) {
                var index = known ?? store.load()
                let changed = index.rebuild(from: sessions)
                if changed > 0 { store.save(index) }
                return (index, changed)
            }.value
            self.indexedVersion = version
            guard changed > 0 || known == nil else { return }
            self.transcriptIndex = index
            if changed > 0 { self.log.notice("transcript index updated: \(changed, privacy: .public) session(s) changed") }
        }
        indexing = work
        await work.value
    }

    /// Everything searchable, brought up to date.
    public func currentSearchIndex() async -> TranscriptIndex {
        await refreshSearchIndex()
        return transcriptIndex
    }

    public func searchTranscripts(_ query: String) async -> [TranscriptSearchHit] {
        let index = await currentSearchIndex()
        return await Task.detached(priority: .userInitiated) { index.search(query) }.value
    }

    /// The transcript around a hit, for reading it without leaving the results.
    public func passage(in sessionID: UUID,
                        around mediaTime: TimeInterval) -> [TranscriptIndex.Line] {
        transcriptIndex.passage(in: sessionID, around: mediaTime)
    }

    /// A recording the interface has been asked to bring into view.
    ///
    /// Set by search, consumed by the recordings list. A published request
    /// rather than a direct call because the list may not exist yet — the user
    /// is looking at the search pane when they ask for it.
    public private(set) var sessionToReveal: UUID?

    public func revealSession(_ id: UUID) {
        sessionToReveal = id
        settings.selectedPane = "meetings"
    }

    public func clearSessionToReveal() { sessionToReveal = nil }

    // MARK: Meeting detection

    /// A meeting Scribe has noticed and is offering to record, or `nil`.
    ///
    /// State rather than a notification, so the offer can be shown in the
    /// window as well as the notification centre and both dismiss together.
    public private(set) var meetingOffer: MeetingOffer? {
        didSet {
            guard oldValue != meetingOffer else { return }
            if let offer = meetingOffer {
                meetingOfferPresenter?(offer)
            } else if let previous = oldValue {
                meetingOfferWithdrawer?(previous.id)
            }
        }
    }

    /// Delivers an offer somewhere the user will see it while they are in a
    /// meeting — a notification, in the macOS app.
    ///
    /// A hook rather than a view observing `meetingOffer`, because the moment
    /// this fires is precisely the moment Scribe's window is most likely to be
    /// closed or buried under a full-screen conferencing app. A view that is
    /// not on screen cannot raise a notification.
    public var meetingOfferPresenter: (@MainActor (MeetingOffer) -> Void)?
    /// Withdraws a delivered offer once it has been answered somewhere else, so
    /// a notification and an in-window banner never disagree.
    public var meetingOfferWithdrawer: (@MainActor (String) -> Void)?

    /// A conferencing app has opened the microphone and Scribe wants an answer.
    public struct MeetingOffer: Identifiable, Sendable, Equatable {
        public let call: MeetingCall
        public let appName: String
        /// What the calendar has for this moment.
        public var title: String?
        /// Seconds until it records by itself. `nil` when it waits to be told.
        public var startsIn: Int?
        public var id: String { "\(call.bundleIdentifier)-\(call.startedAt.timeIntervalSince1970)" }
    }

    private let meetingMonitor = MeetingMonitor()
    private var meetingPolicy = MeetingPromptPolicy()
    private var autoStart: AutoStart?
    private var autoStartTimer: Timer?

    // MARK: - Screen text

    /// Reads the text on screen while a recording runs, when the user has asked
    /// for it.
    ///
    /// Created per recording rather than kept for the app's lifetime, so its
    /// counters and its accumulated text belong to one meeting and there is no
    /// state to reset.
    private var screenTextRecorder: ScreenTextRecorder?

    /// Text read off the screen during the recording that is running now.
    ///
    /// Published so the transcript view can show slides in place as they appear,
    /// which is the point of doing this live rather than at the end.
    public private(set) var liveScreenText: [ScreenTextEntry] = []

    /// What screen text capture has cost so far.
    public private(set) var screenTextCost = ScreenTextCost()

    /// What is being read, in the words to show the user. `nil` when nothing is.
    ///
    /// The in-app half of making this unmistakable. macOS shows its own indicator
    /// that *something* is being captured; this is the answer to the question that
    /// raises, which is what.
    public private(set) var screenTextTarget: String?

    /// Which recognition level is running, and why, for the interface to state.
    public private(set) var screenTextAvailability: ScreenTextRecognitionAvailability = .unknown

    /// Why screen text capture is not running, when the user asked for it.
    ///
    /// Surfaced rather than logged. A user who switched this on and got nothing
    /// needs to know whether the permission is missing or the meeting window
    /// simply is not open, and those have different answers.
    public private(set) var screenTextProblem: String?

    /// Whether the screen is being read right now.
    public var isReadingScreen: Bool { screenTextRecorder?.isCapturing ?? false }

    /// Starts reading the screen, if the user has asked for it.
    ///
    /// Everything here is off the recording's critical path by construction: it
    /// runs in a detached task after `state` is already `.recording`, and every
    /// failure it can have ends in a message rather than in a stopped recording.
    /// A meeting that is being recorded without its slides is a smaller loss than
    /// a meeting that is not being recorded.
    /// The media clock handed to `ScreenTextRecorder`.
    ///
    /// `nonisolated`, and extracted rather than written inline, so the test can
    /// call the production closure from a background queue. That is the only
    /// place the crash was reachable, and a test that builds its own lookalike
    /// closure would have passed while the app still died on the first frame.
    ///
    /// `mediaElapsed(now:)` is pure over the timeline's spans, so reading the
    /// stored value and letting it default `now` to the current instant gives
    /// the same answer the main actor would, without needing the main actor.
    nonisolated func makeScreenTextMediaClock() -> @Sendable () -> TimeInterval {
        { [timelineStorage] in timelineStorage.withLock { $0.mediaElapsed() } }
    }

    private func beginScreenTextCapture() {
        #if os(macOS)
        guard settings.screenTextEnabled else { return }
        guard startOptions.origin != .alwaysListening else {
            // Always-listening starts recordings on its own, from speech. Reading
            // the screen because a conversation was overheard is a considerably
            // larger thing to do unasked than recording audio, and the user
            // consented to the second, not the first.
            log.debug("not reading the screen for an always-listening recording")
            return
        }

        var configuration = ScreenTextRecorder.Configuration()
        configuration.captureInterval = settings.screenTextInterval
        let recorder = ScreenTextRecorder(configuration: configuration)
        screenTextRecorder = recorder
        stoppedScreenText = nil
        liveScreenText = []
        screenTextCost = ScreenTextCost()
        screenTextProblem = nil

        let source = settings.screenTextSource
        let apps = settings.meetingApps
        let clock = makeScreenTextMediaClock()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await recorder.start(source: source, meetingApps: apps, mediaClock: clock)
                self.screenTextTarget = recorder.captureDescription
                self.log.notice("""
                    reading screen text from \
                    \(self.screenTextTarget ?? "?", privacy: .public)
                    """)
            } catch {
                // Reported and dropped. The recording continues either way, and
                // the wording distinguishes the missing grant from a window that
                // is not open, because only one of those is fixable in Settings.
                self.screenTextRecorder = nil
                self.screenTextProblem = (error as? ScreenTextRecorder.StartFailure)?
                    .localizedDescription ?? error.localizedDescription
                self.log.notice("""
                    screen text capture did not start: \
                    \(self.screenTextProblem ?? "?", privacy: .public)
                    """)
            }
        }
        #endif
    }

    /// Pulls the live entries and cost into the published properties.
    ///
    /// Called from the interface timer that already runs while recording, rather
    /// than pushed from the capture queues: a slide appearing is not worth a
    /// main-actor hop of its own, and the timer is already the thing that makes
    /// the recording view move.
    private func refreshScreenText() {
        guard let recorder = screenTextRecorder else { return }
        liveScreenText = recorder.currentEntries
        screenTextCost = recorder.currentCost
        screenTextAvailability = recorder.recognitionAvailability
    }

    /// Stops reading and hands back what was read.
    ///
    /// Returns `nil` when this recording never watched the screen, which is the
    /// distinction `Session.screenText`'s optionality exists to keep.
    private func finishScreenTextCapture() async -> (entries: [ScreenTextEntry],
                                                     cost: ScreenTextCost)? {
        guard let recorder = screenTextRecorder else {
            // Stopped early by the user. What was read before then still
            // belongs to the recording, so hand it over now instead.
            defer { stoppedScreenText = nil }
            return stoppedScreenText
        }
        screenTextRecorder = nil
        let result = await recorder.stop()
        screenTextTarget = nil
        return result
    }

    /// Held when the user stops reading the screen part-way through, so the
    /// entries still reach the session at `stop()`.
    private var stoppedScreenText: (entries: [ScreenTextEntry], cost: ScreenTextCost)?

    /// Stops reading the screen without stopping the recording.
    ///
    /// The audio carries on untouched. Everything read up to this point is kept
    /// and still saved with the session: noticing mid-meeting that something
    /// private is on screen is a reason to stop reading it, not a reason to
    /// lose the slides from the first half.
    ///
    /// The setting goes with it, so the control cannot end up showing "on" over
    /// a capture that is no longer running.
    public func stopReadingScreen() async {
        guard screenTextRecorder != nil else { return }
        stoppedScreenText = await finishScreenTextCapture()
        settings.screenTextEnabled = false
        screenTextProblem = nil
        log.notice("stopped reading the screen at the user's request")
    }

    /// Brings the monitor in line with the setting. Idempotent, so it can be
    /// called on launch and again whenever the setting changes.
    public func refreshMeetingDetection() {
        guard settings.meetingDetection != .off else {
            meetingMonitor.stop()
            endAutoStart()
            meetingOffer = nil
            return
        }
        meetingMonitor.start { [weak self] call in
            self?.meetingDetected(call)
        }
    }

    private func meetingDetected(_ call: MeetingCall) {
        let decision = meetingPolicy.decide(call: call,
                                            watchedApps: settings.meetingApps,
                                            response: settings.meetingDetection,
                                            isRecording: state != .idle,
                                            hasOffer: meetingOffer != nil || autoStart != nil)
        switch decision {
        case .ignore(let reason):
            log.debug("meeting offer skipped for \(call.bundleIdentifier, privacy: .public): \(reason, privacy: .public)")
        case .startRecording(let app):
            log.notice("about to record \(app.bundleIdentifier, privacy: .public)")
            countDown(to: app, call: call)
        case .prompt(let app):
            log.notice("offering to record \(app.bundleIdentifier, privacy: .public)")
            // The offer names the app the user recognises and is keyed to it,
            // not to the helper process that actually opened the microphone.
            meetingOffer = MeetingOffer(
                call: MeetingCall(bundleIdentifier: app.bundleIdentifier,
                                  startedAt: call.startedAt),
                appName: app.name, title: calendarTitleNow())
        }
    }

    private func calendarTitleNow() -> String? { settings.calendarNaming ? calendarTitles.title(at: Date()) : nil }

    /// Gives the user a few seconds to say no before it records by itself.
    private func countDown(to app: MeetingApp, call: MeetingCall) {
        autoStart = AutoStart(app: app, at: Date())
        let title = calendarTitleNow()
        autoStartTimer?.invalidate()
        autoStartTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.stepAutoStart(call, title) } }
        stepAutoStart(call, title)
    }

    private func stepAutoStart(_ call: MeetingCall, _ title: String?) {
        guard var auto = autoStart, state == .idle else { return endAutoStart() }
        let users = MeetingMonitor.processesUsingMicrophone()
        let step = auto.step(now: Date(), isUsingMicrophone: users.contains { MeetingDetection.match($0, in: [auto.app]) != nil })
        autoStart = auto
        switch step {
        case .wait: break
        case .countdown(let seconds):
            meetingOffer = MeetingOffer(call: MeetingCall(bundleIdentifier: auto.app.bundleIdentifier, startedAt: call.startedAt), appName: auto.app.name, title: title, startsIn: seconds)
        case .giveUp:
            meetingOffer = nil
            endAutoStart()
        case .record:
            meetingOffer = nil
            endAutoStart()
            statusMessage = "Recording by itself, because \(auto.app.name) opened the microphone."
            startForMeeting(auto.app)
        }
    }

    private func endAutoStart() {
        autoStart = nil
        autoStartTimer?.invalidate()
        autoStartTimer = nil
    }

    /// Takes the offer up. The offer clears either way, because a prompt that
    /// survives being answered is the thing that makes people stop reading them.
    public func acceptMeetingOffer() {
        guard let offer = meetingOffer else { return }
        endAutoStart()
        meetingOffer = nil
        startForMeeting(MeetingApp(bundleIdentifier: offer.call.bundleIdentifier,
                                   name: offer.appName))
    }

    /// Starts a recording that knows which meeting it belongs to.
    ///
    /// The tag is what makes automatic stopping safe to have: it is the
    /// difference between ending a recording Scribe started for a call that has
    /// since finished, and ending one the user began themselves for reasons
    /// Scribe knows nothing about.
    private func startForMeeting(_ app: MeetingApp) {
        var options = StartOptions()
        options.origin = .meeting
        meetingBeingRecorded = app
        start(options: options)
    }

    public func declineMeetingOffer() {
        endAutoStart()
        meetingOffer = nil
    }

    /// Declines and stops offering for this app. The escape hatch for a browser
    /// on the list that opens the microphone for things that are not meetings.
    public func declineMeetingOfferAndSilenceApp() {
        endAutoStart()
        if let offer = meetingOffer {
            meetingPolicy.silence(offer.call.bundleIdentifier)
            statusMessage = "Scribe will not offer to record \(offer.appName) again "
                + "until you restart it. The app list is in Settings."
        }
        meetingOffer = nil
    }

    // MARK: Noticing the meeting has ended

    /// The app whose call this recording belongs to, or `nil`.
    /// The watched conferencing app seen using the microphone during this
    /// recording, or `nil` if none ever was.
    ///
    /// Settable within the module so the eligibility rule can be tested without
    /// a real call: the alternative is a test that can only assert the negative
    /// case, which is the half that was never broken.
    public internal(set) var meetingBeingRecorded: MeetingApp?

    /// A proposal to stop, waiting on the user, or `nil`.
    ///
    /// State rather than a notification for the same reason `meetingOffer` is:
    /// the moment this fires is the moment Scribe's window is most likely to be
    /// buried under a conferencing app, so it has to be able to reach both a
    /// banner and the notification centre and have them dismiss together.
    public private(set) var meetingEndOffer: MeetingEndOffer? {
        didSet {
            guard oldValue != meetingEndOffer else { return }
            if let offer = meetingEndOffer {
                meetingEndPresenter?(offer)
            } else if let previous = oldValue {
                meetingEndWithdrawer?(previous.id)
            }
        }
    }

    public var meetingEndPresenter: (@MainActor (MeetingEndOffer) -> Void)?
    public var meetingEndWithdrawer: (@MainActor (String) -> Void)?

    public struct MeetingEndOffer: Identifiable, Sendable, Equatable {
        public let appName: String
        public let reason: String
        public let raisedAt: Date
        /// When the recording will stop, or `nil` for a warning that will not
        /// act on its own. Carried on the offer so the banner, the menu bar and
        /// the notification cannot disagree about the deadline.
        public let deadline: Date?
        public var id: String { "\(appName)-\(raisedAt.timeIntervalSince1970)" }

        public var isCountingDown: Bool { deadline != nil }
    }

    /// Seconds until the recording stops on its own, while a countdown stands.
    ///
    /// Published rather than computed by each view so that all three surfaces
    /// show the same number, and so the number on screen is the one the engine
    /// is actually acting on.
    public private(set) var meetingEndCountdownRemaining: TimeInterval?

    private let meetingActivity = MeetingActivityWatcher()
    private var meetingEndTimer: Timer?
    /// Ticks once a second while a countdown is on screen. Separate from the
    /// ten-second supervision timer because a countdown that jumped in ten
    /// second steps would be worse than none — it would look broken, and the
    /// stop could land up to ten seconds after the number reached zero.
    private var meetingEndCountdownTimer: Timer?
    private var meetingDiscoveryTimer: Timer?
    /// The end of the calendar event this recording is named after.
    ///
    /// Read once at the start rather than looked up repeatedly: the recording
    /// belongs to the event it began inside, and a lookup an hour later would
    /// find whatever meeting happens to be on now.
    private var scheduledEnd: Date?

    /// Whether the app this recording belongs to is using the microphone now.
    ///
    /// Reports the watcher's last reading rather than taking one, so the status
    /// file cannot disagree with the decision that was made from it.
    public var isMeetingAppUsingMicrophone: Bool {
        meetingActivity.isWatching ? meetingActivity.isHolding : false
    }

    /// Whether automatic stopping may end this particular recording.
    ///
    /// Evidence, not preference. A recording qualifies once a watched
    /// conferencing app has actually been seen holding the microphone while it
    /// ran — `meetingBeingRecorded` is only ever set by observing that, either
    /// at the start or through `adoptMeetingIfOneAppears()`.
    ///
    /// This used to require the recording to have been *started* by meeting
    /// detection, which excluded the ordinary case of pressing Record when a
    /// call begins. That is the case this feature exists for, so the question
    /// is no longer who started the recording but whether there was a meeting
    /// in it.
    public var isAutoStopEligible: Bool {
        currentSession?.origin == .meeting || meetingBeingRecorded != nil
    }

    /// Begins watching for the end of the call. Called once a recording is
    /// running and has a meeting to belong to.
    private func beginWatchingForMeetingEnd() {
        #if os(macOS)
        // One watcher, two consumers. Mirroring the meeting's mute and noticing
        // that the meeting has finished are the same signal read at two
        // timescales — a release that comes back is a mute, one that does not
        // is an ending — so either feature switched on is reason enough to
        // watch, and neither pays for a second poll.
        let wantsAutoStop = settings.meetingAutoStop != .off
        let wantsMirroring = settings.mirrorMeetingMute
        guard wantsAutoStop || wantsMirroring else { return }
        guard let app = meetingBeingRecorded ?? appUsingMicrophoneNow() else {
            // Nothing is on the microphone yet. That is the person who starts
            // Scribe and then joins the call, which is at least as common as
            // the other order, so this waits for the meeting to turn up rather
            // than concluding there is not one.
            beginLookingForAMeeting()
            return
        }
        watch(app)
        #endif
    }

    /// Attaches the activity watcher to an app known to be on the microphone.
    private func watch(_ app: MeetingApp) {
        #if os(macOS)
        meetingBeingRecorded = app
        scheduledEnd = settings.calendarNaming ? calendarTitles.eventEnd(at: Date()) : nil
        meetingActivity.start(watching: app) { [weak self] held in
            guard let self else { return }
            if held { self.withdrawMeetingEndOffer(because: "the call is active again") }
            self.mirrorMeetingMuteIfEnabled(appIsHoldingMicrophone: held)
            self.evaluateMeetingEnd()
        }
        // The watcher only fires on transitions, and the decision is about how
        // long a transition has held for, so something has to come back and
        // look again. Ten seconds is fine against a two-minute grace and is
        // three orders of magnitude cheaper than the poll it supervises.
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.evaluateMeetingEnd() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meetingEndTimer = timer
        log.notice("""
            watching for the end of \(app.bundleIdentifier, privacy: .public); \
            scheduled end \(self.scheduledEnd?.description ?? "unknown", privacy: .public)
            """)
        #endif
    }

    /// A watched conferencing app on the microphone at this moment, if any.
    private func appUsingMicrophoneNow() -> MeetingApp? {
        #if os(macOS)
        for identifier in MeetingMonitor.processesUsingMicrophone() {
            if let app = MeetingDetection.match(identifier, in: settings.meetingApps) {
                return app
            }
        }
        return nil
        #else
        return nil
        #endif
    }

    /// Waits for a meeting to begin inside a recording that is already running.
    ///
    /// The order people actually do this in varies: some press Record and then
    /// join, some join and then press Record. Only the second was ever handled,
    /// and the first is the one where the recording is most likely to be
    /// forgotten about — Scribe is already in front of you when you start it,
    /// and an hour later it is not.
    ///
    /// Five seconds, and only while no meeting has been found yet. Enumerating
    /// the audio process objects is the same sub-millisecond work
    /// `MeetingActivityWatcher` does at twice this rate, and this stops for
    /// good the moment it finds something.
    private func beginLookingForAMeeting() {
        #if os(macOS)
        guard meetingDiscoveryTimer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.adoptMeetingIfOneAppears() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meetingDiscoveryTimer = timer
        log.notice("no meeting app on the microphone yet; watching for one to join")
        #endif
    }

    private func adoptMeetingIfOneAppears() {
        #if os(macOS)
        guard state.isActive, meetingBeingRecorded == nil else {
            stopLookingForAMeeting()
            return
        }
        guard let app = appUsingMicrophoneNow() else { return }
        stopLookingForAMeeting()
        log.notice("adopted \(app.bundleIdentifier, privacy: .public) mid-recording")
        watch(app)
        #endif
    }

    private func stopLookingForAMeeting() {
        meetingDiscoveryTimer?.invalidate()
        meetingDiscoveryTimer = nil
    }

    /// Follows the conferencing app onto and off the microphone, when the user
    /// has asked for that and the app is one it can work for.
    ///
    /// "Can work for" is doing real work in that sentence. An app mutes
    /// observably only if it closes the input device to do so; a WebRTC app
    /// sets `track.enabled = false` and keeps the stream open, which is
    /// invisible from outside the process and was measured to be so — see
    /// `Settings.mirrorMeetingMute`. For those apps this method simply never
    /// fires, because the watcher never sees a release until the call ends.
    ///
    /// Nothing here distinguishes "muted" from "left the call": both are the
    /// app letting go of the microphone, and only time tells them apart. So
    /// this mutes immediately and `MeetingEnd` decides, two minutes later,
    /// whether that release was the end of the meeting after all. Muting first
    /// is the right way round — the cost of muting a call that turned out to be
    /// over is nothing, and the cost of recording a room the user thought they
    /// were muted in is a great deal more.
    private func mirrorMeetingMuteIfEnabled(appIsHoldingMicrophone held: Bool) {
        guard settings.mirrorMeetingMute, state.isActive else { return }
        // `.mirrored` rather than `.manual`, which is what stops an app coming
        // back from un-muting somebody who muted themselves in Scribe.
        setMicrophoneMuted(!held, source: .mirrored)
    }

    private func stopWatchingForMeetingEnd() {
        meetingActivity.stop()
        meetingEndTimer?.invalidate()
        meetingEndTimer = nil
        stopMeetingEndCountdownTimer()
        stopLookingForAMeeting()
        meetingEndOffer = nil
        meetingBeingRecorded = nil
        scheduledEnd = nil
    }

    private func evaluateMeetingEnd() {
        guard state == .recording, meetingActivity.isWatching else { return }
        let decision = MeetingEnd.decide(response: settings.meetingAutoStop,
                                         isEligible: isAutoStopEligible,
                                         releasedAt: meetingActivity.releasedAt,
                                         offeredAt: meetingEndOffer?.raisedAt,
                                         scheduledEnd: scheduledEnd,
                                         grace: settings.meetingAutoStopGrace,
                                         countdown: settings.meetingAutoStopCountdown)
        switch decision {
        case .keepRecording(let why):
            log.debug("not stopping: \(why, privacy: .public)")
        case .confirm(let why):
            guard meetingEndOffer == nil else { return }
            log.notice("proposing to stop: \(why, privacy: .public)")
            meetingEndOffer = MeetingEndOffer(appName: meetingAppName,
                                              reason: why,
                                              raisedAt: Date(),
                                              deadline: nil)
        case .countdown(let why, let remaining):
            meetingEndCountdownRemaining = remaining
            guard meetingEndOffer == nil else { return }
            let raisedAt = Date()
            log.notice("""
                proposing to stop: \(why, privacy: .public); \
                stopping in \(Int(remaining), privacy: .public)s unless declined
                """)
            meetingEndOffer = MeetingEndOffer(appName: meetingAppName,
                                              reason: why,
                                              raisedAt: raisedAt,
                                              deadline: raisedAt.addingTimeInterval(remaining))
            startMeetingEndCountdownTimer()
        case .stop(let why):
            log.notice("auto-stopping: \(why, privacy: .public)")
            statusMessage = "Stopped because \(meetingAppName) left the call."
            stopMeetingEndCountdownTimer()
            meetingEndOffer = nil
            stop(reason: .meetingEnded)
        }
    }

    private var meetingAppName: String {
        meetingBeingRecorded?.name ?? "The meeting app"
    }

    private func startMeetingEndCountdownTimer() {
        guard meetingEndCountdownTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickMeetingEndCountdown() }
        }
        RunLoop.main.add(timer, forMode: .common)
        meetingEndCountdownTimer = timer
    }

    /// Counts the standing offer down and ends the recording when it expires.
    ///
    /// Driven from the deadline on the offer rather than from
    /// `evaluateMeetingEnd`, so that the number on screen and the moment the
    /// recording stops are the same fact and cannot drift apart. It also means
    /// a deadline, once shown, is always honoured: `evaluateMeetingEnd` returns
    /// early whenever the watcher is not running, which would otherwise leave a
    /// countdown ticking down to nothing at all.
    private func tickMeetingEndCountdown() {
        guard let deadline = meetingEndOffer?.deadline, state == .recording else {
            stopMeetingEndCountdownTimer()
            return
        }
        let remaining = deadline.timeIntervalSinceNow
        guard remaining <= 0 else {
            meetingEndCountdownRemaining = remaining
            return
        }
        log.notice("auto-stopping: the countdown ran out")
        statusMessage = "Stopped because \(meetingAppName) left the call."
        stopMeetingEndCountdownTimer()
        meetingEndOffer = nil
        stop(reason: .meetingEnded)
    }

    private func stopMeetingEndCountdownTimer() {
        meetingEndCountdownTimer?.invalidate()
        meetingEndCountdownTimer = nil
        meetingEndCountdownRemaining = nil
    }

    /// Puts a warning on screen as though the meeting had just ended.
    ///
    /// For checking the three surfaces agree — banner, menu bar and
    /// notification — which otherwise requires sitting through a real call and
    /// waiting out the grace period to see one frame of the result. It raises a
    /// genuine offer through the same property the real path uses, so what is
    /// being looked at is the real interface and not a mock of it. It does not
    /// stop anything on its own: no deadline is set unless the policy is one
    /// that counts down, and the countdown timer then ends the recording
    /// exactly as it would have.
    public func raiseSyntheticMeetingEndOffer() {
        guard state == .recording else {
            log.notice("no recording is running, so there is nothing to propose stopping")
            return
        }
        let raisedAt = Date()
        let countsDown = settings.meetingAutoStop == .ask
        meetingEndOffer = MeetingEndOffer(
            appName: meetingBeingRecorded?.name ?? "A meeting app",
            reason: "Raised for verification",
            raisedAt: raisedAt,
            deadline: countsDown
                ? raisedAt.addingTimeInterval(settings.meetingAutoStopCountdown) : nil)
        if countsDown {
            meetingEndCountdownRemaining = settings.meetingAutoStopCountdown
            startMeetingEndCountdownTimer()
        }
    }

    /// Takes the proposal up.
    public func acceptMeetingEndOffer() {
        guard meetingEndOffer != nil else { return }
        meetingEndOffer = nil
        stopMeetingEndCountdownTimer()
        stop(reason: .meetingEnded)
    }

    /// Declines it and stops proposing for this recording.
    ///
    /// A prompt that comes back after being dismissed is the thing that makes
    /// people stop reading prompts, and this one arrives while somebody is
    /// still talking.
    public func declineMeetingEndOffer() {
        meetingEndOffer = nil
        stopMeetingEndCountdownTimer()
        stopLookingForAMeeting()
        // Giving up the watcher means giving up mirroring with it, so a mute it
        // put on has to come off now or it would never come off at all: the
        // thing that would have un-muted has just been switched off. The user
        // said keep recording, and a recording with a silently dead microphone
        // is not what they meant.
        if muteSource == .mirrored { setMicrophoneMuted(false, source: .mirrored) }
        meetingActivity.stop()
        meetingEndTimer?.invalidate()
        meetingEndTimer = nil
        statusMessage = "Still recording. Scribe will not ask again for this recording."
    }

    /// Pulls a standing proposal back down, cancelling any countdown with it.
    ///
    /// The case this exists for is the call coming back: a release that looked
    /// like an ending turns out to have been a reconnect or a long mute. The
    /// countdown has to die with it, because a recording that stopped sixty
    /// seconds into a meeting that had resumed would be the worst failure this
    /// feature could have.
    private func withdrawMeetingEndOffer(because reason: String) {
        guard meetingEndOffer != nil else { return }
        log.notice("withdrawing the stop proposal: \(reason, privacy: .public)")
        meetingEndOffer = nil
        stopMeetingEndCountdownTimer()
        statusMessage = "Still recording — \(reason)."
    }

    // MARK: Bulk repair

    /// Progress of a bulk re-transcription, or `nil` when none is running.
    public private(set) var bulkProgress: BulkTranscriptionProgress?
    private var bulkTask: Task<Void, Never>?
    private var isStoppingBulk = false

    /// Recordings whose transcript is one side of a conversation and could be
    /// repaired by a single pass over the mix.
    public var oneSidedSessions: [Session] {
        BulkTranscription.oneSidedCandidates(in: sessions)
    }

    /// Re-transcribes every one-sided recording from its mixed track.
    ///
    /// Three properties this has to have, all of them because 23 recordings at
    /// roughly a minute each is long enough that something will interrupt it:
    ///
    /// **It banks work as it goes.** Each session is saved the moment its
    /// transcript lands, so stopping — or crashing, or quitting — loses at most
    /// the recording in flight.
    ///
    /// **It is resumable without remembering anything.** The candidate list is
    /// recomputed from what is on disk, and a repaired recording is no longer
    /// one-sided, so running this again simply picks up the rest. There is no
    /// resume token to get out of step with reality.
    ///
    /// **It does not block.** The recorder stays usable throughout; this is
    /// reported through the same banner the post-stop finalisation uses.
    public func startBulkRetranscription() {
        guard bulkTask == nil else { return }
        guard state == .idle, transcription.state == .idle else {
            lastError = "Stop the current recording or transcription before repairing "
                + "saved transcripts — they would compete for the same speech resources."
            return
        }
        let candidates = oneSidedSessions
        guard !candidates.isEmpty else {
            statusMessage = "No recordings need repairing: none of them has a transcript "
                + "that is missing one side of the conversation."
            return
        }

        isStoppingBulk = false
        bulkProgress = BulkTranscriptionProgress(total: candidates.count)
        lastError = nil
        log.notice("bulk re-transcribe starting over \(candidates.count, privacy: .public) session(s)")

        bulkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var completed = 0
            var failed = 0

            for candidate in candidates {
                if self.isStoppingBulk { break }
                self.bulkProgress = BulkTranscriptionProgress(total: candidates.count,
                                                              completed: completed,
                                                              failed: failed,
                                                              currentTitle: candidate.title,
                                                              isStopping: false)
                // Re-read rather than trusting the snapshot taken when the run
                // started: minutes have passed, and the user may have renamed
                // or re-transcribed this one in the meantime.
                guard let session = try? self.store.load(id: candidate.id) else {
                    failed += 1
                    continue
                }
                let segments = await self.transcription.transcribeSession(
                    session, store: self.store, preferredSource: .mixed)
                guard !segments.isEmpty else {
                    failed += 1
                    self.log.error("""
                        bulk re-transcribe got no text for \
                        \(session.id.uuidString, privacy: .public)
                        """)
                    continue
                }
                do {
                    // Keeps the old one first, and fails rather than go on without a copy.
                    self.upsert(try self.store.replaceTranscript(of: session.id, with: segments))
                    self.onMeetingReady(session.id)
                    completed += 1
                } catch {
                    failed += 1
                    self.log.error("""
                        bulk re-transcribe could not save \
                        \(session.id.uuidString, privacy: .public): \
                        \(error.localizedDescription, privacy: .public)
                        """)
                }
            }

            let final = BulkTranscriptionProgress(total: candidates.count,
                                                  completed: completed,
                                                  failed: failed)
            // Said through the same banner as everything else, and said in all
            // three outcomes — finished, stopped early, finished with failures
            // — because they are indistinguishable once the progress bar goes.
            self.statusMessage = final.completionMessage(wasStopped: self.isStoppingBulk)
            self.log.notice("""
                bulk re-transcribe ended: \(completed, privacy: .public) done, \
                \(failed, privacy: .public) failed, \
                stopped=\(self.isStoppingBulk, privacy: .public)
                """)
            self.bulkProgress = nil
            self.bulkTask = nil
            self.isStoppingBulk = false
        }
    }

    /// Asks a bulk run to stop after the recording it is working on.
    ///
    /// Deliberately not immediate. Cancelling mid-inference would throw away a
    /// pass that is most of the way through and leave that recording with its
    /// transcript archived but not replaced, which is a worse state than either
    /// end of the operation.
    public func stopBulkRetranscription() {
        guard bulkTask != nil, !isStoppingBulk else { return }
        isStoppingBulk = true
        if var progress = bulkProgress {
            progress.isStopping = true
            bulkProgress = progress
        }
        log.notice("bulk re-transcribe asked to stop")
    }

    /// Clears the last error, so the banner that shows it can be dismissed.
    public func dismissLastError() {
        lastError = nil
    }

    /// Puts a message in front of the user through the banner everything else
    /// reports through.
    ///
    /// `statusMessage` is `private(set)` so that the recorder's own narration
    /// cannot be overwritten from anywhere in the app. Always Listening does
    /// have things to say — that it came back armed after a relaunch, what it
    /// captured before being turned off — and they belong in the same strip as
    /// every other message rather than in a second one of its own.
    public func report(_ message: String?) {
        statusMessage = message
    }

    /// Releases every locale reservation. Called from
    /// `applicationWillTerminate`, because reservations are a global resource
    /// capped at five and they demonstrably survive the process that took
    /// them — a leak here permanently shrinks the budget for every app on the
    /// machine until something else releases it.
    public func releaseSpeechReservations() async {
        await transcription.releaseAllReservations()
    }

    public func deleteSession(_ id: UUID) {
        #if os(macOS)
        deepTranscripts?.forget(id)
        catchUp?.forget(id)
        onDeleted(id)
        #endif
        try? store.delete(id: id)
        // Dropped from the list here rather than waiting for the re-read, so
        // the row goes when the user asks for it to go.
        sessions.removeAll { $0.id == id }
        reloadSessions()
    }

    /// Deletes several sessions, re-reading the folder once at the end.
    ///
    /// Not a loop over `deleteSession`, and the difference is not cosmetic: that
    /// would schedule a full `loadAll()` per session, which is the read measured
    /// taking minutes on this machine. Clearing thirty test recordings is exactly
    /// the case that makes it visible.
    ///
    /// Failures are collected and reported rather than swallowed. These are
    /// recordings the user cannot get back, so "deleted" has to mean deleted —
    /// a row that vanishes from the list while its folder survives on disk would
    /// be a quiet lie about something irreplaceable. The single-session path
    /// discards its error with `try?`, which is defensible for one row the user
    /// is watching and not for a batch they are not.
    @discardableResult
    public func deleteSessions(_ ids: some Collection<UUID>) -> Int {
        guard !ids.isEmpty else { return 0 }
        let doomed = Set(ids)
        var removed = Set<UUID>()
        var failedTitles: [String] = []

        for id in doomed {
            #if os(macOS)
            deepTranscripts?.forget(id)
            catchUp?.forget(id)
            onDeleted(id)
            #endif
            do {
                try store.delete(id: id)
                removed.insert(id)
            } catch {
                failedTitles.append(sessions.first { $0.id == id }?.title ?? "Untitled")
                log.error("""
                    could not delete \(id.uuidString, privacy: .public): \
                    \(error.localizedDescription, privacy: .public)
                    """)
            }
        }

        // Only the ones that actually went. A failed deletion keeps its row, or
        // the user loses the only handle they had on it.
        sessions.removeAll { removed.contains($0.id) }
        reloadSessions()

        if !failedTitles.isEmpty {
            lastError = failedTitles.count == 1
                ? "Could not delete \"\(failedTitles[0])\". It is still in your recordings."
                : "Could not delete \(failedTitles.count) recordings. They are still in your list."
        }
        log.notice("deleted \(removed.count) of \(doomed.count) sessions")
        return removed.count
    }

    /// Removes a session without re-reading the recordings folder.
    ///
    /// The counterpart of `upsert`, and for the same reason. Always Listening
    /// deletes on two paths — a conversation that turned out to be empty, and
    /// retention aging one out — and both can happen several times in a row.
    /// Going through `deleteSession` would schedule a full `loadAll()` per
    /// deletion, which is the read that was measured taking minutes on this
    /// machine. The caller already knows exactly which row went.
    ///
    /// `reason` is logged rather than shown. Automatic deletion has to leave a
    /// trail, because the alternative is a user noticing something missing and
    /// having no way to find out what removed it.
    public func discardSession(_ id: UUID, reason: String) {
        #if os(macOS)
        deepTranscripts?.forget(id)
        catchUp?.forget(id)
        onDeleted(id)
        #endif
        do {
            try store.delete(id: id)
            sessions.removeAll { $0.id == id }
            log.notice("discarded \(id.uuidString, privacy: .public): \(reason, privacy: .public)")
        } catch {
            log.error("""
                could not discard \(id.uuidString, privacy: .public) (\(reason, privacy: .public)): \
                \(error.localizedDescription, privacy: .public)
                """)
        }
    }

    public func renameSession(_ id: UUID, to title: String) {
        guard var session = try? store.load(id: id) else { return }
        session.title = title
        // Marks the title as the user's, which is what stops anything deriving
        // over the top of it later.
        session.titleSource = .user
        try? store.save(session)
        upsert(session)
    }

    /// Names a meeting after what it was about, while it still has the name that the clock gave it.
    public func nameAfterContent(_ id: UUID, _ title: String) {
        guard id != currentSession?.id || state == .idle, var session = try? store.load(id: id), session.isUnnamed else { return }
        session.title = title
        try? store.save(session)
        upsert(session)
    }

    /// Reads the calendar and offers to grant access if it has not been asked
    /// for. Driven from settings, never from the record button.
    public let calendarTitles = CalendarTitles()

    @discardableResult
    public func requestCalendarAccess() async -> CalendarTitles.Access {
        let result = await calendarTitles.requestAccess()
        switch result {
        case .granted:
            statusMessage = "Scribe will name new recordings after the meeting on your calendar."
        case .denied:
            statusMessage = "Without calendar access, recordings keep their date-and-time names. "
                + "You can change this in System Settings › Privacy & Security › Calendars."
        case .restricted:
            statusMessage = "Calendar access is restricted on this Mac, so recordings will keep "
                + "their date-and-time names."
        case .notDetermined:
            break
        }
        return result
    }

    // MARK: - Timer

    private func scheduleAutoStop() {
        cancelAutoStop()
        scheduledLimit = settings.autoStopAfter
        guard let limit = settings.autoStopAfter, limit > 0 else {
            remaining = nil
            return
        }
        let alreadyRecorded = timeline.mediaElapsed()
        let left = limit - alreadyRecorded
        guard left > 0 else {
            stop(reason: .timerElapsed)
            return
        }
        remaining = left
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + left)
        timer.setEventHandler { [weak self] in
            self?.stop(reason: .timerElapsed)
        }
        autoStopTimer = timer
        timer.resume()
    }

    private func cancelAutoStop() {
        autoStopTimer?.cancel()
        autoStopTimer = nil
    }

    private func startUITimer() {
        stopUITimer()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickUI() }
        }
        RunLoop.main.add(t, forMode: .common)
        uiTimer = t
    }

    private func stopUITimer() {
        uiTimer?.invalidate()
        uiTimer = nil
    }

    /// Applies settings that the user can change while a recording is running.
    ///
    /// Without this the settings UI lies: gains were copied into the mixer once
    /// at `start()`, and changing the auto-stop timer mid-recording updated the
    /// displayed countdown while the timer that actually fires kept the old
    /// deadline.
    private func syncLiveSettings() {
        guard state.isActive, let mixer = sink?.mixer else { return }
        mixer.micGain = settings.micGain
        mixer.systemGain = settings.systemAudioGain
        if settings.autoStopAfter != scheduledLimit, state == .recording {
            scheduleAutoStop()
        }
    }

    /// What is wrong with one side of the recording, while it can still be put right.
    public private(set) var trackNotice: TrackHealth.Notice?
    private var trackHealth: TrackHealth?
    /// A notification, because in a call it is the call that is on the screen.
    public var trackNoticePresenter: (@MainActor (TrackHealth.Notice) -> Void)?

    public func dismissTrackNotice() { trackNotice = nil }

    private func watchTracks(_ levels: AudioMixer.Levels) {
        guard state == .recording, var health = trackHealth else { return }
        let new = health.take(you: levels.micRMS, others: levels.systemRMS, isMuted: isMicrophoneMuted || !settings.micEnabled, at: ProcessInfo.processInfo.systemUptime)
        if let new {
            log.notice("one side is silent: \(new.rawValue, privacy: .public)")
            trackNotice = new
            trackNoticePresenter?(new)
        } else if health.current == nil, trackHealth?.current != nil { trackNotice = nil }
        trackHealth = health
    }

    private func tickUI() {
        mediaElapsed = timeline.mediaElapsed()
        wallElapsed = timeline.wallElapsed()
        syncLiveSettings()

        if let levels = sink?.mixer.currentLevels {
            // Light smoothing so the meter decays rather than flickering.
            micLevel = max(levels.micRMS * 3.0, micLevel * 0.75)
            systemLevel = max(levels.systemRMS * 3.0, systemLevel * 0.75)
            micLevel = min(1, micLevel)
            systemLevel = min(1, systemLevel)
            watchTracks(levels)
        }

        micCallbacks = micCapture?.callbackCount ?? 0
        #if os(macOS)
        systemTapCallbacks = systemTap?.callbackCount ?? 0
        outputDeviceChanges = systemTap?.rebuildCount ?? outputDeviceChanges
        // A slide appearing is not worth a main-actor hop of its own, and this
        // timer is already what makes the recording view move.
        refreshScreenText()
        #endif

        if let limit = settings.autoStopAfter, limit > 0, state == .recording {
            remaining = max(0, limit - mediaElapsed)
        } else if settings.autoStopAfter == nil {
            remaining = nil
        }

        if diskGuard.level == .warning, statusMessage == nil {
            statusMessage = "Low disk space: \(diskGuard.formattedAvailable) left."
        }
    }

    // MARK: - Failure detection

    #if os(macOS)
    private func checkTapIsDelivering() {
        guard state.isActive, systemAudioActive else { return }
        if (systemTap?.callbackCount ?? 0) == 0 {
            lastError = "System audio produced no data. The tap was created but never "
                      + "delivered audio, which usually means the System Audio Recording "
                      + "permission is missing, or the app was launched directly instead "
                      + "of through Finder."
        }
    }
    #endif

    private func handleDiskCritical() {
        guard state == .recording else { return }
        pause(auto: true)
        statusMessage = "Paused automatically: only \(diskGuard.formattedAvailable) left."
        log.error("auto-paused: disk critical")
    }

    // MARK: - Idle sleep

    /// A meeting recorder that lets the machine sleep is useless. `beginActivity`
    /// is the supported way to hold off idle sleep without any entitlement.
    ///
    /// macOS only, and deliberately with no iOS substitute. The obvious one is
    /// `UIApplication.isIdleTimerDisabled`, and it would be wrong twice over:
    /// the `audio` background mode already keeps capture running with the
    /// screen locked, so it buys nothing, and holding the screen on for a
    /// two-hour meeting is the single most expensive thing an iPhone app can
    /// do to a battery. A recorder that flattens the phone it is recording on
    /// has not solved the problem.
    private func beginIdleSleepPrevention() {
        #if os(macOS)
        guard idleSleepToken == nil else { return }
        idleSleepToken = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated],
            reason: "Recording audio")
        #endif
    }

    private func endIdleSleepPrevention() {
        #if os(macOS)
        if let token = idleSleepToken {
            ProcessInfo.processInfo.endActivity(token)
            idleSleepToken = nil
        }
        #endif
    }

    // MARK: - Sleep and wake (macOS)

    #if os(macOS)

    /// Sleeping the machine stops the audio hardware without telling anyone.
    ///
    /// The engine holds `idleSystemSleepDisabled` while recording, so the Mac
    /// will not doze off on its own — but that says nothing about the lid being
    /// closed or the user picking Sleep from the menu, both of which force it.
    /// When that happens the mic engine and the tap's aggregate device stop
    /// delivering, and on wake they may come back silent while still reporting
    /// themselves as running, which would produce a file that looks the right
    /// length and contains nothing.
    ///
    /// So the recording is paused *before* sleep, which stops writes at a known
    /// point, and on wake the capture stack is rebuilt and the recording
    /// resumed. Pausing rather than stopping keeps it one session with one
    /// timeline, and the pause is recorded in `pauseCount` like any other.
    ///
    /// If the machine never wakes — battery dies while asleep — the loss is
    /// bounded by the same rolling-segment mechanism as a crash, and
    /// `SessionRecovery` reassembles what was written.
    private func observePowerNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        let willSleep = center.addObserver(forName: NSWorkspace.willSleepNotification,
                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleWillSleep() }
        }
        let didWake = center.addObserver(forName: NSWorkspace.didWakeNotification,
                                         object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDidWake() }
        }
        sleepObservers = [willSleep, didWake]
    }

    private func handleWillSleep() {
        guard state == .recording else { return }
        log.info("system going to sleep; pausing the recording")
        isPausedForSleep = true
        pause(auto: true)
        statusMessage = "Paused because the Mac went to sleep. It will resume on wake."
        // Persist immediately: after this the process may not get another
        // chance to write anything.
        persistCurrentSession()
    }

    private func handleDidWake() {
        sleepWakeCycles += 1
        guard isPausedForSleep else { return }
        isPausedForSleep = false
        log.info("system woke; rebuilding capture and resuming")

        // The aggregate device can survive sleep as an object while its IOProc
        // never fires again, so it is rebuilt unconditionally rather than
        // tested. Rebuilding a healthy tap costs a couple of seconds of
        // silence; not rebuilding a dead one costs the rest of the meeting.
        if let tap = systemTap, !tap.rebuild(reason: "woke from sleep") {
            lastError = "System audio could not be restarted after the Mac woke. "
                      + "The microphone is still recording."
            systemAudioActive = false
        }

        restartMicCapture(reason: "woke from sleep")

        guard state == .paused else { return }
        resume()
        statusMessage = "Resumed after waking from sleep."
    }

    /// Forces the system-audio stack to be torn down and rebuilt around the
    /// current default output device.
    ///
    /// The same thing the output-device listener does. Exposed so that the
    /// rebuild can be exercised deterministically from the control channel,
    /// rather than only by physically plugging headphones in at the right
    /// moment.
    @discardableResult
    public func rebuildSystemAudio() -> Bool {
        guard let tap = systemTap else { return false }
        let ok = tap.rebuild(reason: "requested by the control channel")
        if !ok {
            lastError = "The sound of the others could not be opened again. Check that the call plays on this Mac."
            systemAudioActive = false
        }
        return ok
    }

    // MARK: - Input device changes

    /// The mic is captured through an `AVAudioEngine` bound to a specific
    /// device, so unplugging a USB interface or switching the default input
    /// mid-meeting leaves the engine attached to something that is gone. The
    /// output side is handled inside `SystemAudioTap`, which owns the
    /// aggregate device that pins the output; this is the input equivalent.
    private func observeInputDeviceChanges() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        // Delivered on a background queue, never on `.main`. Core Audio fires
        // this in bursts while a device settles, and the handler below has to
        // stop and start an AVAudioEngine — seconds of blocking work for a
        // Continuity microphone. Doing that on the main thread froze the UI
        // timer and the control channel hard enough that the media clock
        // stopped advancing, which is how this was found.
        let queue = DispatchQueue(label: "com.scribe.device-listener", qos: .userInitiated)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inputDeviceChanges += 1
                self.refreshInputDevices()
                // Only when following the system default. A user who pinned a
                // specific device meant it, and should not be silently moved.
                guard self.settings.preferredMicDeviceUID == nil else { return }
                guard self.state == .recording || self.state == .paused else { return }
                // Nothing to move to is a different event from moving to
                // something else, and it is the one the safety guarantee is
                // about: unplugging the only microphone mid-meeting. Rebuilding
                // onto a device that is not there would throw, and the throw
                // would be reported as a fault rather than as a cable.
                if MeetingMonitor.defaultInputDevice() == AudioObjectID(kAudioObjectUnknown) {
                    self.isMicrophoneCaptureLive = false
                    self.handleMicrophoneEvent(.deviceLost)
                } else if self.isMicrophoneCaptureLive {
                    self.handleMicrophoneEvent(.deviceChanged)
                } else {
                    self.handleMicrophoneEvent(.deviceReturned)
                }
            }
        }
        inputDeviceListener = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
    }

    #endif  // os(macOS) — sleep, wake and input-device changes

    // MARK: - Audio session and app lifecycle (iOS)

    #if os(iOS)

    /// Wires the three things iOS can do to a recording in progress.
    ///
    /// This is the iOS counterpart of the Mac's sleep/wake and device-change
    /// handling, and it is a bigger surface: on a Mac, capture is taken away
    /// only by hardware disappearing, whereas on a phone the OS itself is a
    /// competitor for the microphone and wins whenever it likes.
    private func observeAudioSession() {
        inputRouteDescription = AudioSessionController.describeCurrentRoute()

        audioSession.onInterruptionBegan = { [weak self] reason in
            self?.handleInterruptionBegan(reason)
        }
        audioSession.onInterruptionEnded = { [weak self] resumption in
            self?.handleInterruptionEnded(resumption)
        }
        audioSession.onRouteChanged = { [weak self] reason in
            self?.handleRouteChanged(reason)
        }
        audioSession.onMediaServicesReset = { [weak self] in
            self?.handleMediaServicesReset()
        }
        audioSession.startObserving()
    }

    /// The recording is paused through exactly the same path a user pause
    /// takes, so the timeline, the transcript's media clock, the auto-stop
    /// budget and the pause count all stay consistent. An interruption is a
    /// pause the user did not ask for, not a different kind of event.
    private func handleInterruptionBegan(_ reason: String) {
        #if os(iOS)
        // An interruption takes the session away, and standby has no recording
        // to pause — so the mode is simply over. Reporting that is not optional:
        // a phone call that silently unarmed the phone would leave the watch
        // offering a Start that has quietly gone back to being impossible.
        if isArmed, state == .idle {
            disarm(reason: "Standby ended: \(reason). Open Scribe on your iPhone "
                         + "to arm it again.")
            return
        }
        #endif
        guard state == .recording else { return }
        openInterruptionStart = timeline.mediaElapsed()
        pause(auto: true)
        statusMessage = "Paused: \(reason)."
        // Persist immediately. An interruption is often the prelude to the app
        // being suspended and then killed, and after this point there may be
        // no further chance to write anything.
        persistCurrentSession()
    }

    private func handleInterruptionEnded(_ resumption: AudioSessionController.Resumption) {
        switch resumption {
        case .automatic:
            guard state == .paused else { return }
            resume()
            statusMessage = "Resumed after the interruption."
        case .needsUser:
            // Deliberately not a silent no-op, which is what the obvious
            // implementation of "only resume when shouldResume is set" turns
            // into: the recording would sit paused with a stale "Paused:
            // another app took the microphone" message and no way back that
            // the user could see. The flag is what the Record screen turns
            // into a Resume button.
            guard state == .paused else { return }
            awaitingManualResume = true
            statusMessage = "The interruption ended, but the system did not release "
                          + "the microphone on its own. Tap Resume to carry on."
        }
    }

    /// A route change invalidates the engine's input format but not the file
    /// being written. `restartMicCapture` rebuilds the `AVAudioEngine` around
    /// the new route while the `SegmentedRecorder` keeps writing the same
    /// segment, so a headset connected mid-meeting costs a second of audio
    /// rather than a container boundary in the middle of a sentence.
    private func handleRouteChanged(_ reason: String) {
        routeChanges = audioSession.routeChangeCount
        inputRouteDescription = audioSession.currentRouteDescription
        guard state == .recording || state == .paused else { return }
        restartMicCapture(reason: reason)
        statusMessage = "Microphone now: \(inputRouteDescription)."
    }

    /// `mediaserverd` died. Every audio object this process holds is a stale
    /// handle, including the engine and the converter inside it, so the whole
    /// capture graph is discarded and rebuilt. The writers survive — they are
    /// `AVAudioFile`s, not media-server objects — so the recording continues
    /// into the same segment.
    private func handleMediaServicesReset() {
        mediaServicesResets = audioSession.mediaServicesResetCount
        guard state == .recording || state == .paused else { return }
        log.error("rebuilding the capture graph after a media services reset")
        sink?.mixer.stop()
        restartMicCapture(reason: "the audio system was reset")
        sink?.mixer.start()
        statusMessage = "The audio system was reset; recording was rebuilt and continued."
    }

    private func closeOpenInterruption() {
        guard let start = openInterruptionStart else { return }
        openInterruptionStart = nil
        interruptions.append(Session.Interruption(
            startMediaTime: start,
            endMediaTime: timeline.mediaElapsed(),
            reason: "the microphone was taken by the system"))
    }

    /// Frees the whisper context when the app leaves the foreground.
    ///
    /// iOS refuses Metal command submission to a backgrounded app, and a
    /// whisper context holds a live `MTLDevice` and its compiled pipelines.
    /// Keeping it resident across a backgrounding is both useless — the next
    /// inference would fail — and the largest single allocation the app makes,
    /// which is exactly what jetsam looks for when it decides who to kill
    /// while a recording is still running.
    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.beginBackgroundTaskIfRecording()
                    Task { await self.transcription.releaseGPUResources() }
                }
            })
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.endBackgroundTask()
                    self.transcription.allowGPU()
                }
            })
    }

    /// Buys the recorder the system's grace period across the transition into
    /// the background.
    ///
    /// The `audio` background mode is what actually keeps capture alive, and it
    /// only applies while the session is running. The gap this covers is the
    /// other one: a stop initiated just as the app is backgrounded has a
    /// container stitch to finish, and that is file work rather than audio
    /// work, so nothing about the audio mode protects it.
    private func beginBackgroundTaskIfRecording() {
        guard state.isActive || state == .stopping else { return }
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Scribe recording") {
            [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    #endif  // os(iOS)

    // MARK: - The microphone lifeline
    //
    // Everything that can happen to the microphone during a recording arrives
    // here, and nothing in this section calls `stop()`. That is the guarantee
    // the user asked for first and it is the one worth stating plainly: mute,
    // an unplugged interface, a rebuild that threw, a grant revoked in System
    // Settings — a Mac recording has a second source, and half a recording is
    // worth infinitely more than the nothing you get by ending it.
    //
    // The decision itself lives in `MicrophoneLifeline`, in ScribeCore, where
    // it is a pure function over an enum and can be tested exhaustively with no
    // audio hardware at all. This half is the plumbing that carries out a
    // verdict — and `MicrophoneVerdict` has no case that could ask for a stop,
    // so the guarantee holds by construction rather than by everyone
    // remembering.

    /// Whether microphone audio is currently being written into the recording.
    public private(set) var isMicrophoneMuted = false
    /// Why it is muted, or `nil` when it is not.
    public private(set) var muteSource: MuteSource?
    /// Whether a microphone capture is actually running and delivering.
    ///
    /// Distinct from `isMicrophoneMuted`: muted-and-healthy and broken-and-
    /// trying-to-recover both stop microphone audio reaching the file, and the
    /// interface has to be able to tell the user which one it is.
    public private(set) var isMicrophoneCaptureLive = false
    /// Stretches of this recording with no microphone in them, closed ones
    /// first and at most one open at the end.
    public private(set) var microphoneGaps: [Session.MicrophoneGap] = []
    /// Number of times the microphone was reopened after failing, for the
    /// status file and the diagnostics pane.
    public private(set) var micRecoveries = 0

    /// Why the microphone is not reaching the recording, in the fewest words
    /// that still separate the causes, or `nil` when it is.
    ///
    /// The interface needs this as one string rather than as three flags,
    /// because the requirement is that the user is never unsure which sources
    /// are live — and "muted", "muted by the meeting" and "the microphone is
    /// gone and I am trying to get it back" are three different things to be
    /// sure about.
    public var microphoneSuspensionNote: String? {
        guard state.isActive, settings.micEnabled else { return nil }
        if hasLostMicrophonePermission { return "No microphone access" }
        if isMicrophoneMuted {
            return muteSource == .mirrored ? "Muted in the meeting" : "Muted"
        }
        if wantsMicCapture && !isMicrophoneCaptureLive { return "Reconnecting…" }
        return nil
    }

    private var openMicGap: (start: TimeInterval, reason: String)?
    /// Whether this recording is meant to have a microphone at all.
    ///
    /// The repair path used to test `micCapture != nil` instead, and that is a
    /// trap: a rebuild that fails leaves `micCapture` nil, so every subsequent
    /// attempt was refused by its own guard and the microphone stayed off for
    /// the rest of the recording. One unlucky moment while a device settled
    /// cost the whole meeting's microphone track, silently.
    private var wantsMicCapture = false
    /// Latched for the rest of the recording. A grant that has been taken away
    /// fails every start until the user puts it back, so retrying would be a
    /// loop that never terminates and un-gating would be a lie.
    private var hasLostMicrophonePermission = false
    private var micRetryTimer: DispatchSourceTimer?
    private var micRetryAttempt = 0
    private var micFeedsTranscription = false

    /// The one closure the microphone is ever captured with.
    ///
    /// Static and taking everything it needs as parameters so that the initial
    /// start and every later rebuild are provably the same code. They were two
    /// copies, and the copies had already drifted apart over transcription
    /// routing.
    ///
    /// `@Sendable`, unlike the copies it replaces, because it is now built on
    /// the main actor and handed to a capture that starts on a detached task.
    /// Everything it closes over is safe to cross: the sink is independently
    /// thread-safe and the coordinator is main-actor isolated with a
    /// `nonisolated` intake.
    private static func micHandler(sink: CaptureSink,
                                   feedsTranscription: Bool,
                                   coordinator: TranscriptionCoordinator)
        -> @Sendable (UnsafePointer<Float>, Int, Int) -> Void {
        { samples, frames, channels in
            // The mute gate comes first, before the mixer, so that a muted
            // microphone is absent from the mix and from the level meter as
            // well as from its own track. A mute the meter kept twitching
            // through would be a mute nobody believed.
            guard sink.micWritesEnabled else { return }
            sink.mixer.pushMic(samples, frames: frames, channels: channels)
            guard sink.writesEnabled else { return }
            sink.micRecorder?.write(samples, frames: frames, channels: channels)
            if feedsTranscription {
                coordinator.consumeCaptureFrames(samples, frames: frames, channels: channels)
            }
        }
    }

    /// Mutes or unmutes the microphone without touching the capture.
    ///
    /// The capture keeps running on purpose. Stopping an `AVAudioEngine` and
    /// starting it again is the operation that can be refused — by a device
    /// that went away in between, by a route that changed, by TCC — and a mute
    /// that might fail to un-mute is worse than no mute at all. `MicCapture`
    /// was already built around that seam for armed standby: the handler is the
    /// only thing between the tap and the writers, and swapping what it does is
    /// an operation with no failure mode.
    ///
    /// `source` decides precedence. A mute the user pressed themselves is not
    /// undone by a conferencing app that was observed to unmute, because the
    /// user's own decision is the one that has to survive.
    public func setMicrophoneMuted(_ muted: Bool, source: MuteSource = .manual) {
        guard state.isActive else { return }
        if !muted, muteSource == .manual, source == .mirrored {
            log.debug("not un-muting: the user muted this themselves")
            return
        }
        guard muted != isMicrophoneMuted else {
            // Still worth recording the reason changing hands, so that a user
            // who mutes in Scribe while already mirrored-muted stays muted when
            // the meeting unmutes.
            if muted, source == .manual { muteSource = .manual }
            return
        }
        isMicrophoneMuted = muted
        muteSource = muted ? source : nil
        handleMicrophoneEvent(muted ? .muted : .unmuted,
                              detail: muted ? source.displayName : nil)
        log.notice("""
            microphone \(muted ? "muted" : "unmuted", privacy: .public) \
            (\(source.rawValue, privacy: .public))
            """)
        persistCurrentSession()
    }

    /// Flips the mute. What the toolbar button and the menu bar item call.
    public func toggleMicrophoneMute() {
        setMicrophoneMuted(!isMicrophoneMuted, source: .manual)
    }

    /// Carries out a microphone event. The only route by which any of them
    /// reach the recording.
    private func handleMicrophoneEvent(_ event: MicrophoneEvent, detail: String? = nil) {
        guard state.isActive else { return }
        let verdict = MicrophoneLifeline.verdict(for: event)
        if event == .permissionRevoked { hasLostMicrophonePermission = true }

        // Mute outranks every other opinion about whether to write, and a
        // revoked grant outranks both. Deriving the gate from the state rather
        // than taking it straight from the verdict is what makes the events
        // compose: a device coming back while the user is muted has to come
        // back muted, and reading `verdict.writesMicrophone` alone would
        // silently un-mute them at the worst possible moment.
        let gateOpen = verdict.writesMicrophone
            && !isMicrophoneMuted
            && !hasLostMicrophonePermission
        sink?.micWritesEnabled = gateOpen
        sink?.mixer.micSuspended = !gateOpen

        // A gap covers any stretch where microphone audio is not reaching the
        // file, whether that is because the gate is shut or because the gate is
        // open onto a capture that is not running. Two causes, one condition,
        // and therefore no way to leave a gap open or closed by mistake.
        if gateOpen && isMicrophoneCaptureLive {
            closeMicrophoneGap()
        } else {
            openMicrophoneGap(reason: detail ?? MicrophoneLifeline.gapReason(for: event))
        }

        if verdict.rebuildsCapture {
            restartMicCapture(reason: String(describing: event))
        }
        if verdict.retriesUntilItWorks {
            scheduleMicRetryIfNeeded()
        } else if !verdict.rebuildsCapture {
            cancelMicRetry()
        }

        if let note = verdict.note {
            if verdict.isProblem { lastError = note } else { statusMessage = note }
        }
    }

    private func openMicrophoneGap(reason: String) {
        guard openMicGap == nil else { return }
        openMicGap = (start: timeline.mediaElapsed(), reason: reason)
    }

    private func closeMicrophoneGap() {
        guard let open = openMicGap else { return }
        openMicGap = nil
        let end = timeline.mediaElapsed()
        // A gap shorter than a second is a device settling, not something a
        // user needs told about at the bottom of their transcript.
        guard end - open.start >= 1 else { return }
        microphoneGaps.append(Session.MicrophoneGap(startMediaTime: open.start,
                                                    endMediaTime: end,
                                                    reason: open.reason))
    }

    /// The gaps as they stand, including one still open at this instant.
    private var microphoneGapsForSaving: [Session.MicrophoneGap] {
        var gaps = microphoneGaps
        if let open = openMicGap {
            gaps.append(Session.MicrophoneGap(startMediaTime: open.start,
                                              endMediaTime: nil,
                                              reason: open.reason))
        }
        return gaps
    }

    private func resetMicrophoneState() {
        cancelMicRetry()
        isMicrophoneMuted = false
        muteSource = nil
        isMicrophoneCaptureLive = false
        microphoneGaps = []
        openMicGap = nil
        micRecoveries = 0
        micRetryAttempt = 0
        wantsMicCapture = false
        hasLostMicrophonePermission = false
    }

    /// Keeps trying to get the microphone back, on a widening interval.
    ///
    /// A recording that has lost its microphone is not in a steady state, and
    /// the device-change notification cannot be relied on to bring it back: a
    /// USB interface reappearing as the same default device may not change the
    /// default at all, so nothing would fire. This is the thing that makes
    /// "briefly disconnected" actually brief.
    private func scheduleMicRetryIfNeeded() {
        guard wantsMicCapture, state.isActive else { return }
        guard micCapture == nil || !isMicrophoneCaptureLive else { return }
        guard micRetryTimer == nil else { return }
        // 2 s, 4 s, 8 s, then every 15 s for as long as the recording lasts.
        // It never gives up, because the recording it is repairing has not.
        let delay = min(15.0, pow(2.0, Double(min(micRetryAttempt, 3))) )
        micRetryAttempt += 1
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.micRetryTimer = nil
            guard self.wantsMicCapture, self.state.isActive,
                  !self.isMicrophoneCaptureLive else { return }
            self.restartMicCapture(reason: "retrying the microphone")
        }
        micRetryTimer = timer
        timer.resume()
    }

    private func cancelMicRetry() {
        micRetryTimer?.cancel()
        micRetryTimer = nil
    }

    #if os(macOS)
    /// Hears from a capture that the system stopped and that could not open its device again.
    private func listen(to capture: MicCapture) {
        capture.onLost = { [weak self, weak capture] in
            Task { @MainActor in
                guard let self, let capture, self.micCapture === capture else { return }
                self.isMicrophoneCaptureLive = false
                self.handleMicrophoneEvent(.captureFailed)
            }
        }
    }
    #endif

    /// Stops and restarts microphone capture around the same sink, so the
    /// recording continues into the same files.
    ///
    /// The `AVAudioEngine` stop and start both run off the main actor. They
    /// are slow — a Continuity microphone takes seconds to attach — and this
    /// is called from a device-change notification that can arrive several
    /// times in a row while the hardware settles, so `isRestartingMic`
    /// collapses a burst into one restart.
    private func restartMicCapture(reason: String) {
        // `wantsMicCapture` rather than `micCapture != nil`. See the note on
        // that property: guarding on the live capture meant a rebuild could
        // only ever be attempted while one was already working, so the first
        // failure was permanent.
        guard settings.micEnabled, wantsMicCapture, let sink else { return }
        guard !isRestartingMic else {
            log.info("mic restart already in flight; ignoring \(reason)")
            return
        }
        isRestartingMic = true
        log.info("restarting microphone capture: \(reason)")

        let outgoing = micCapture
        micCapture = nil

        let deviceUID = settings.preferredMicDeviceUID
        let handler = Self.micHandler(sink: sink,
                                      feedsTranscription: micFeedsTranscription,
                                      coordinator: transcription)
        let wasLive = isMicrophoneCaptureLive

        Task.detached(priority: .userInitiated) { [weak self] in
            outgoing?.stop()
            let capture = MicCapture()
            var failure: String?
            // Distinguished from any other failure because the response is
            // different in kind: everything else is worth retrying and this is
            // not, since a grant only comes back when the user goes and
            // restores it.
            var deniedPermission = false
            do {
                try capture.start(deviceUID: deviceUID, handler: handler)
            } catch {
                failure = error.localizedDescription
                if case MicCaptureError.permissionDenied = error { deniedPermission = true }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isRestartingMic = false
                if let failure {
                    self.isMicrophoneCaptureLive = false
                    self.log.error("mic restart failed: \(failure, privacy: .public)")
                    // Reported through the lifeline rather than by setting
                    // `lastError` here, so that a failure also schedules the
                    // retry and opens the gap. Setting the message directly is
                    // what the old code did, and it is why a failed rebuild
                    // looked handled while leaving the microphone off forever.
                    self.handleMicrophoneEvent(deniedPermission
                                               ? .permissionRevoked : .captureFailed)
                } else {
                    self.micCapture = capture
                    #if os(macOS)
                    self.listen(to: capture)
                    #endif
                    self.micCallbacks = 0
                    self.micRestarts += 1
                    self.isMicrophoneCaptureLive = true
                    self.micRetryAttempt = 0
                    self.cancelMicRetry()
                    if !wasLive {
                        self.micRecoveries += 1
                        self.handleMicrophoneEvent(.captureRestored)
                    }
                }
            }
        }
    }

    /// Everything that must be on disk before the process may end. The app and the recording tests
    /// both quit through this.
    ///
    /// Bounded so a stuck finalisation cannot wedge the quit. Two waits, because two different
    /// things are at stake. The audio must be on disk before the process exits, and that is what
    /// the first loop covers: it is quick and it is not optional. The transcript's native-script
    /// pass is a refinement of a session that is already saved and playable, so it gets a generous
    /// but firm budget, and quitting inside it costs at worst some romanized text that
    /// re-transcribing the session recovers.
    public func finishBeforeQuitting() async {
        if state.canStop { stop() }
        let audioDeadline = Date().addingTimeInterval(20)
        while state != .idle, Date() < audioDeadline { try? await Task.sleep(for: .milliseconds(100)) }
        let transcriptDeadline = Date().addingTimeInterval(30)
        while isFinalisingTranscript, Date() < transcriptDeadline { try? await Task.sleep(for: .milliseconds(100)) }
        await releaseSpeechReservations()
    }

    // MARK: - Test hooks

    #if os(macOS)
    /// Runs exactly what `NSWorkspace.willSleepNotification` runs.
    ///
    /// Posting that notification into `NSWorkspace.shared.notificationCenter`
    /// from inside the process does not deliver to local observers — measured,
    /// and the reason an earlier version of the hardening suite reported that
    /// sleep handling did nothing when in fact nothing had been signalled. The
    /// control channel therefore calls the handler directly, so the test
    /// drives the same code the system does.
    /// Drives the microphone lifeline the way a real failure would.
    ///
    /// Honest about what it is: this posts the event, it does not break the
    /// hardware. It exists because the one failure that matters most —
    /// `MicCapture.start` throwing mid-recording — cannot be provoked from
    /// outside. Destroying the device Scribe is bound to makes the *restart*
    /// happen but not fail, because the engine falls back to the new default
    /// and succeeds; there is no way to leave a Mac with no input device at all
    /// without making the machine unusable for the rest of the run.
    ///
    /// So the verification does both. `Scripts/verify-mic-safety.sh` genuinely
    /// destroys the audio device out from under a running recording, which
    /// covers the real path, and calls this to cover the branch that real path
    /// cannot reach. What is being asserted either way is the same: the
    /// recording is still running afterwards and the file is whole.
    public func simulateMicrophoneEvent(_ name: String) {
        let event: MicrophoneEvent? = switch name {
        case "lost": .deviceLost
        case "failed": .captureFailed
        case "restored": .captureRestored
        case "revoked": .permissionRevoked
        case "changed": .deviceChanged
        default: nil
        }
        guard let event else {
            log.error("unknown simulated microphone event: \(name, privacy: .public)")
            return
        }
        if event == .deviceLost || event == .captureFailed { isMicrophoneCaptureLive = false }
        handleMicrophoneEvent(event)
    }

    public func simulateSystemSleep() { handleWillSleep() }

    public func simulateSystemWake() { handleDidWake() }
    #endif

    // MARK: - Crash recovery

    /// Looks for recordings whose segments were never joined.
    ///
    /// `announce` is false when a recovery has just run: the caller's own
    /// account of what happened is the thing the user needs to read, and this
    /// scan used to overwrite it. That was the whole of the "nothing happens"
    /// bug — the failure report was written to `statusMessage` and then
    /// replaced, one line later, by this method's "can be recovered" notice
    /// for the very session that had just failed.
    public func scanForRecoverableSessions(announce: Bool = true) {
        let scan = recovery.scan()
        recoverableSessions = scan.offerable
        unrecoverableSessions = scan.unrecoverable
        log.info("""
            found \(scan.offerable.count) recoverable and \
            \(scan.unrecoverable.count) unrecoverable session(s)
            """)
        guard announce, !recoverableSessions.isEmpty else { return }
        let count = recoverableSessions.count
        statusMessage = count == 1
            ? "One recording was interrupted and can be recovered."
            : "\(count) recordings were interrupted and can be recovered."
    }

    /// Reassembles every orphaned recording found, then reloads the list.
    public func recoverAllSessions() async {
        guard !isRecovering else { return }
        // Concatenation is the same container-level work a stop does, and it
        // would contend with a live recording's own finalisation.
        guard state == .idle else {
            statusMessage = "Stop the current recording before recovering an interrupted one."
            return
        }
        isRecovering = true
        defer { isRecovering = false }

        let attempted = recoverableSessions.count
        var recovered = 0
        var partial = 0
        var totalSeconds: TimeInterval = 0
        var lost = 0
        var failures: [String] = []
        // Recordings that produced nothing. Named for the user, and their full
        // reasons kept for the log and the verification harness — this is the
        // outcome that used to be reported nowhere at all.
        var emptyHanded: [String] = []
        var emptyHandedReasons: [String] = []

        for orphan in recoverableSessions {
            let outcome = await recovery.reassemble(
                orphan, keepSegments: settings.keepSegmentsAfterConcat)
            if outcome.didRecoverAudio {
                recovered += 1
                totalSeconds += outcome.recoveredDuration
                if outcome.isPartial { partial += 1 }
            } else {
                emptyHanded.append("“\(orphan.title)”")
                emptyHandedReasons.append("“\(orphan.title)”: "
                    + (outcome.failureRecord?.reason ?? "recovery produced no audio."))
            }
            lost += outcome.lostSegments.count
            failures += outcome.failures
        }

        var report = "Recovered \(recovered) of \(attempted) interrupted "
                   + "recording(s), \(formatDuration(totalSeconds)) of audio"
        if partial > 0 {
            report += "; \(partial) came back partial"
        }
        if lost > 0 {
            report += "; \(lost) segment(s) were mid-write and unreadable"
        }
        if !failures.isEmpty {
            report += ". Problems: " + failures.joined(separator: "; ")
        }
        lastRecoveryReport = emptyHandedReasons.isEmpty
            ? report
            : report + ". " + emptyHandedReasons.joined(separator: " ")
        log.info("\(self.lastRecoveryReport ?? report, privacy: .public)")

        // Rescan before speaking, not after. This is the ordering the bug
        // turned on: the scan repopulates the banner state and used to
        // overwrite whatever the report had just said.
        scanForRecoverableSessions(announce: false)
        reloadSessions()

        if emptyHanded.isEmpty {
            statusMessage = report
            return
        }

        // A recovery that rescued nothing is a failure, and it says so in the
        // error banner — which, unlike `statusMessage`, is not suppressed while
        // a recovery banner is on screen and does not clear itself.
        //
        // The reason itself is deliberately *not* repeated here. It is already
        // stated in full, per recording and with the buttons to act on it, by
        // the "could not be recovered" banner, and that one survives relaunch.
        // Printing the same paragraph twice, one above the other, reads as two
        // separate failures.
        statusMessage = recovered > 0 ? report : nil
        let names = emptyHanded.joined(separator: ", ")
        lastError = (recovered > 0 ? report + ". " : "")
            + (emptyHanded.count == 1
               ? "Recovery could not rescue \(names): no readable audio came back. "
               : "Recovery could not rescue \(emptyHanded.count) recordings (\(names)). ")
            + "Nothing was deleted. What failed and what you can do about it is listed "
            + "under “could not be recovered” above."
    }

    /// Dismisses the offer without touching the files, so a user who does not
    /// want the audio is not nagged and does not lose it either.
    ///
    /// Deliberately in-memory only: the offer returns on the next launch,
    /// because "not now" is not "never".
    public func dismissRecovery() {
        recoverableSessions = []
        statusMessage = nil
    }

    /// Stops offering an interrupted recording while keeping every file.
    ///
    /// Unlike `dismissRecovery` this is remembered across launches, so a user
    /// who has decided they do not want a recording reassembled is not asked
    /// again — and still has the audio if they change their mind.
    public func keepWithoutRecovering(_ orphan: SessionRecovery.Orphan) {
        if !recovery.keepWithoutRecovering(orphan) {
            lastError = "Could not note your choice for “\(orphan.title)”, "
                      + "so it may be offered again."
        }
        scanForRecoverableSessions(announce: false)
    }

    /// Gets rid of an interrupted recording's files at the user's explicit
    /// request, via the Trash so the choice stays reversible.
    ///
    /// The only route by which unrecovered audio leaves the library. Nothing in
    /// the recovery path calls it on the user's behalf.
    public func discardUnrecoverableSession(_ orphan: SessionRecovery.Orphan) {
        do {
            try recovery.discard(orphan)
            statusMessage = "Moved “\(orphan.title)” and its \(orphan.segmentCount) "
                          + "segment(s) to the Trash."
            lastError = nil
        } catch {
            lastError = "Could not remove “\(orphan.title)”: \(error.localizedDescription)"
        }
        scanForRecoverableSessions(announce: false)
        reloadSessions()
    }

    /// Puts an interrupted recording back in the offer, for a user who wants
    /// to try again after a failed attempt.
    public func retryRecovery(of orphan: SessionRecovery.Orphan) {
        recovery.clearFailure(in: orphan.directory)
        scanForRecoverableSessions(announce: false)
    }

    // MARK: - Export

    /// Writes a session's audio, transcript and metadata into a folder.
    ///
    /// Defaults to `~/Documents/Scribe/Exports`, so nothing leaves the app's
    /// own directory unless the user picks somewhere else.
    @discardableResult
    public func exportCombined(_ id: UUID,
                               layout: AudioExportLayout = .mixed,
                               to parentDirectory: URL? = nil) async -> CombinedExport? {
        guard let session = try? store.load(id: id) else {
            lastError = "That recording could not be loaded."
            return nil
        }
        let exporter = SessionExporter(store: store,
                                       scriptPreference: settings.scriptPreference)
        let destination = parentDirectory ?? exporter.defaultExportRoot
        do {
            let export = try await Task.detached(priority: .userInitiated) {
                try exporter.exportCombined(session, layout: layout,
                                            to: destination, overwrite: true)
            }.value
            lastExportURL = export.directory
            lastExportSummary = "Exported \(export.files.count) file(s), "
                              + ByteCountFormatter.string(fromByteCount: export.totalByteCount,
                                                          countStyle: .file)
                              + " to " + export.directory.lastPathComponent
            statusMessage = lastExportSummary
            return export
        } catch {
            lastError = "Export failed: \(error.localizedDescription)"
            return nil
        }
    }

    /// Copies a session's audio into `directory`.
    @discardableResult
    public func exportAudio(_ id: UUID,
                            layout: AudioExportLayout,
                            to directory: URL? = nil) async -> [ExportedFile] {
        guard let session = try? store.load(id: id) else {
            lastError = "That recording could not be loaded."
            return []
        }
        let exporter = SessionExporter(store: store,
                                       scriptPreference: settings.scriptPreference)
        let destination = directory ?? exporter.defaultExportRoot
        do {
            let files = try await Task.detached(priority: .userInitiated) {
                try exporter.exportAudio(session, layout: layout, to: destination)
            }.value
            lastExportURL = destination
            lastExportSummary = "Exported \(files.count) audio file(s) to "
                              + destination.lastPathComponent
            statusMessage = lastExportSummary
            return files
        } catch {
            lastError = "Audio export failed: \(error.localizedDescription)"
            return []
        }
    }

    // MARK: - Teardown

    private func teardownCapture() {
        #if os(iOS)
        // While armed, the capture is handed back to standby rather than
        // stopped. Stopping it would mean the next start from the wrist needs a
        // cold activation, which iOS refuses to a backgrounded app — so the
        // second recording of an armed session would fail where the first
        // succeeded, which is exactly the kind of inconsistency that makes a
        // remote untrustworthy.
        if reclaimArmedCapture(micCapture) {
            micCapture = nil
        } else {
            micCapture?.stop()
            micCapture = nil
        }
        #else
        micCapture?.stop()
        micCapture = nil
        #endif
        #if os(macOS)
        try? systemTap?.stop()
        systemTap = nil
        // Handed to a task and dropped here, in that order. Dropping the
        // reference first is what stops the tap callback — which may still be
        // draining — from feeding an analyzer that is being torn down, and
        // shutting it down asynchronously keeps the recogniser's teardown off
        // the path that hands the recorder back to the user. Nothing wants its
        // last verdict: the conversation it was watching is already over.
        if let watch = systemSpeechWatch {
            systemSpeechWatch = nil
            systemSpeechTeardown = Task.detached { await watch.stop() }
        }
        systemSpeechWatchError = nil
        #endif
        sink?.mixer.stop()
        #if os(macOS)
        // Belt and braces: if a tap instance escaped the reference above, its
        // aggregate device is still registered and would outlive the process.
        SystemAudioTap.destroyRegisteredObjects()
        #endif
    }

    /// Removes the process-wide observers. Called from the app delegate on the
    /// way out; also safe to call twice.
    public func removeSystemObservers() {
        #if os(macOS)
        let center = NSWorkspace.shared.notificationCenter
        for observer in sleepObservers { center.removeObserver(observer) }
        sleepObservers = []

        if let block = inputDeviceListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
            inputDeviceListener = nil
        }
        #else
        audioSession.stopObserving()
        for observer in lifecycleObservers { NotificationCenter.default.removeObserver(observer) }
        lifecycleObservers = []
        #endif
    }

    private func persistCurrentSession() {
        guard var session = currentSession else { return }
        session.timeline = timeline
        session.duration = timeline.mediaElapsed()
        session.pauseCount = pauseCount
        // Including a gap that is still open, so a recording recovered after a
        // crash still says the microphone was off rather than presenting the
        // silence with no explanation.
        let gaps = microphoneGapsForSaving
        session.microphoneGaps = gaps.isEmpty ? nil : gaps
        currentSession = session
        try? store.save(session)
    }

    private static func describe(_ reason: StopReason) -> String {
        switch reason {
        case .user: "Stopped by the user"
        case .timerElapsed: "Timer elapsed"
        case .diskCritical: "Stopped because the disk was nearly full"
        case .meetingEnded: "Stopped because the meeting ended"
        case .failure(let message): "Failed: \(message)"
        }
    }
}
