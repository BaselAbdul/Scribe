import AVFoundation
import CoreMedia
import Foundation
import Observation
import os
import ScribeCore

/// Runs both engines, routes between them, and owns the transcript the UI
/// binds to.
///
/// The ordering here is the whole design, so it is worth stating plainly:
///
/// 1. Apple's `en_US` transcriber runs continuously and its text is published
///    the moment it arrives. Nothing is ever withheld pending a language
///    decision — a user watching English scroll past should never see it
///    stall because the router is thinking.
/// 2. **The language decision comes from the audio, not from the text.** A
///    `tiny` whisper model runs language identification over a 1.5 s rolling
///    window every 0.15 s, costing 33 ms a window, and those votes are what
///    move the committed language. Measured switch latency is 1.29 s median.
/// 3. Each *final* Apple result is tagged from the language-ID windows covering
///    its own time range, and its per-token confidence is folded in as
///    confirmation. Confidence used to be the trigger; it arrives only on final
///    results, roughly every three seconds, which put a 2.8 s floor under
///    detection and made the end-to-end switch take 4.8 s.
/// 4. If the decision is Hindustani, that utterance's audio is pulled back out
///    of `AudioHistory` and sent to the large whisper model, and the segment's
///    text is **replaced in place** with native Nastaliq or Devanagari when it
///    returns. The romanized version is kept alongside so the correction is
///    inspectable rather than a silent overwrite.
///
/// So English is real-time, the language decision lands in about 1.3 s, and
/// Hindustani costs one further whisper inference — roughly a second — arriving
/// as a retroactive correction to text the user could already read.
@MainActor
@Observable
public final class TranscriptionCoordinator {

    public enum State: String, Sendable, Equatable {
        case idle
        case preparing
        case running
        case finishing
        case unavailable
    }

    /// Measured behaviour, surfaced in the UI and asserted on by the
    /// verification harness. Claims about latency should be checkable.
    public struct Metrics: Sendable, Equatable, Codable {
        /// One entry per committed language switch.
        public var switches: [LanguageSwitch] = []
        public var whisperInferences: Int = 0
        public var whisperTotalSeconds: Double = 0
        public var whisperLastSeconds: Double = 0
        public var appleResults: Int = 0
        public var droppedAudioFrames: Int = 0
        public var pendingWhisperJobs: Int = 0
        /// Seconds of audio actually handed to the recogniser. Compared
        /// against the recording's own length, this is what distinguishes
        /// "the recogniser stopped producing" from "it was never fed".
        public var audioSecondsFed: Double = 0
        public var analyzerInputs: Int = 0
        /// Language-ID windows actually sent to the model.
        public var languageIDWindows: Int = 0
        /// Windows whose evidence was too weak to count. Worth surfacing rather
        /// than hiding: a high abstention rate means the audio is not carrying
        /// the signal, which is a different problem from the router deciding
        /// wrongly.
        public var languageIDAbstentions: Int = 0
        public var languageIDTotalSeconds: Double = 0
        public var languageIDLastSeconds: Double = 0
        /// Wall-clock seconds between a window's audio being captured and its
        /// vote being applied, summed. This is the part of switch latency that
        /// is the pipeline's rather than the hysteresis's.
        public var languageIDLagTotalSeconds: Double = 0
        /// Windows the windower produced that inference never saw, because the
        /// queue in front of it was full.
        ///
        /// This is the metric whose absence hid the bug this whole path was
        /// rewritten for. Windows arrive every 0.15 s; on a real meeting, with
        /// the 574 MB model transcribing on the same GPU, one `tiny` inference
        /// measured 146 ms. That is not "keeping up with room to spare", it is
        /// running at capacity, and the queue's eviction policy then discarded
        /// the overflow without anyone counting it. A quarter of the recording's
        /// windows never happened and nothing said so.
        public var languageIDWindowsDropped: Int = 0
        /// Windows the windower produced, whether or not they were inferred.
        /// `languageIDWindows` counts only the ones that were.
        public var languageIDWindowsProduced: Int = 0
        /// Finalised utterances that no informative window overlapped, so their
        /// language came from the committed state rather than from evidence.
        ///
        /// The honest name for the failure mode: a silent fall back to whatever
        /// was committed, which at the start of a recording is always English.
        public var languageIDUncoveredSegments: Int = 0
        /// Utterances tagged from a nearby window rather than an overlapping
        /// one. Better founded than the committed state, and still worth
        /// counting separately from a direct hit.
        public var languageIDNearbySegments: Int = 0

        public var whisperMeanSeconds: Double {
            whisperInferences > 0 ? whisperTotalSeconds / Double(whisperInferences) : 0
        }

        public var languageIDMeanSeconds: Double {
            languageIDWindows > 0 ? languageIDTotalSeconds / Double(languageIDWindows) : 0
        }

        public var languageIDMeanLagSeconds: Double {
            languageIDWindows > 0 ? languageIDLagTotalSeconds / Double(languageIDWindows) : 0
        }

        public struct LanguageSwitch: Sendable, Equatable, Codable {
            public let from: String
            public let to: String
            /// Media time at which the first utterance of the new language
            /// began — the moment the speaker actually switched.
            public let speakerSwitchedAtMediaTime: TimeInterval
            /// Media time at which the utterance that confirmed the switch
            /// ended.
            public let committedAtMediaTime: TimeInterval
            /// Seconds of the new language that had to be spoken before the
            /// switch was committed. This is the number the ~1.5 s budget is
            /// about.
            ///
            /// On the acoustic path this is *voiced* seconds, with pauses
            /// excluded, because the hysteresis threshold it is measured against
            /// is itself about how much speech was heard rather than how much
            /// time passed.
            public let speechSecondsToCommit: TimeInterval
            /// Wall-clock seconds between that utterance ending and the
            /// decision being published: pure processing lag, separate from
            /// how much speech the hysteresis required.
            public let processingLagSeconds: TimeInterval
            /// Which signal moved the committed language.
            public let trigger: String
        }
    }

    // MARK: Observable state

    /// Finalised segments, ordered by start time.
    public private(set) var segments: [TranscriptSegment] = []
    /// The live, still-changing tail. Rendered distinctly so the user can see
    /// what is provisional.
    public private(set) var volatileSegment: TranscriptSegment?
    public private(set) var state: State = .idle
    public private(set) var committedLanguage: TranscriptLanguage = .english
    public private(set) var lastError: String?
    public private(set) var statusMessage: String?
    public private(set) var metrics = Metrics()
    /// Progress of a whole-session re-transcription, 0...1, or `nil` when none
    /// is running.
    public private(set) var reprocessingProgress: Double?
    /// Which session `reprocessingProgress` belongs to. A sessions list shows
    /// one row per session, and without this every row would display the
    /// progress of whichever one is actually being worked on. `nil` when the
    /// pass came from a bare file rather than a saved session.
    public private(set) var reprocessingSessionID: UUID?
    /// Rationale for the most recent routing decision, for the UI inspector.
    public private(set) var lastRoutingRationale: String?
    /// Running account of every routing and register decision.
    ///
    /// Worth keeping in the shipping build rather than behind a debug flag: a
    /// transcript that picked the wrong script is a user-visible problem, and
    /// "why" is otherwise unanswerable after the fact. Bounded so a long
    /// meeting cannot grow it without limit.
    public private(set) var routingLog: [String] = []

    private func note(_ message: String) {
        routingLog.append(message)
        if routingLog.count > 400 { routingLog.removeFirst(routingLog.count - 400) }
    }

    /// Whether a whisper model is on disk, which is what decides if Urdu and
    /// Hindi can come back in native script at all.
    ///
    /// Stored rather than computed off the filesystem on every read, because a
    /// computed property cannot notify `@Observable`: a view that asked before
    /// a download finished would keep claiming no model until something
    /// unrelated redrew it.
    public private(set) var isWhisperAvailable: Bool = WhisperEngine.isAvailable

    /// The Speech framework's `SpeechAnalyzer` only exists on macOS 26 and
    /// iOS 26, so this is a version check rather than a capability query.
    /// Written against the OS directly because `AppleSpeechEngine` itself is
    /// gated and cannot be named outside an availability check.
    public var isAppleEngineAvailable: Bool {
        if #available(macOS 26, iOS 26, *) { return true }
        return false
    }

    /// The OS the Speech analyzer first shipped in, named for the platform the
    /// message will be read on. A phone user told they need macOS 26 learns
    /// nothing.
    private static var minimumOSDescription: String {
        #if os(macOS)
        "macOS 26"
        #else
        "iOS 26"
        #endif
    }

    /// Every segment plus the live tail, which is what a transcript view wants
    /// to render.
    public var displaySegments: [TranscriptSegment] {
        guard let volatileSegment else { return segments }
        return segments + [volatileSegment]
    }

    // MARK: Private

    private let log = Logger(subsystem: "com.scribe.app", category: "Transcription")
    private let settings: Settings
    private let modelStore: WhisperModelStore
    private var router: LanguageRouter
    /// Held separately from the router because the register question gets
    /// re-asked after whisper has produced clean native script, which is long
    /// after the router has moved on.
    private var lexicon: RegisterLexicon
    private let history = AudioHistory()
    private var feed: TranscriptionAudioFeed?
    private var appleEngine: (any TranscriptionEngine)?
    private var whisperEngine: WhisperEngine?
    private var drainTask: Task<Void, Never>?
    private var appleResultsTask: Task<Void, Never>?
    private var whisperTasks: [UUID: Task<Void, Never>] = [:]
    private var whisperLoadTask: Task<Void, Never>?
    /// Recent native-script text, kept **per language**, for use as whisper's
    /// `initial_prompt`.
    ///
    /// Segregating by language is not tidiness, it is a correctness fix. The
    /// first version of this fed whisper the last few transcript lines
    /// regardless of language, and because `initial_prompt` conditions the
    /// decoder's orthography as much as its vocabulary, handing an Urdu decode
    /// a prompt of Latin-script English made it answer in **romanized Latin** —
    /// destroying the entire point of running whisper. Measured: the Urdu
    /// utterance came back as "Maav, Kitijay, Mujhi, Aap Se, Aek, Zaruri" with
    /// an English prompt, and as native Nastaliq without one.
    private var recentContext: [TranscriptLanguage: [String]] = [:]
    private var source: AudioSource = .mixed
    /// Wall clock corresponding to media time zero, so a media-time stamp can
    /// be turned into a processing-lag measurement.
    private var mediaTimeOrigin: Date?
    private var pendingSwitchStart: (language: TranscriptLanguage, mediaTime: TimeInterval)?
    private var modelWatchTask: Task<Void, Never>?

    // MARK: Acoustic language ID

    private var languageID: AcousticLanguageIdentifier?
    private var windower = LanguageIDWindower()
    private var languageIDLoadTask: Task<Void, Never>?
    private var languageIDConsumer: Task<Void, Never>?
    private var languageIDWindows: AsyncStream<LanguageIDWindower.Window>.Continuation?
    /// Recent votes, so a phrase can be tagged from the windows that overlap it
    /// rather than from whatever the committed language happens to be when the
    /// transcriber gets round to finalising.
    ///
    /// Bounded to a few seconds' worth. Apple's finals lag its audio by up to
    /// three seconds and phrases are capped at 0.9 s, so sixty windows at a
    /// 0.15 s hop is nine seconds of cover — ample, and flat over a long meeting.
    private var recentVotes: [LanguageRouter.AcousticVote] = []
    private static let voteHistoryLimit = 60
    /// Onset of the utterance the last vote belonged to, for spotting the
    /// boundary between one utterance and the next.
    private var lastVoteOnset: TimeInterval?

    /// Whether acoustic language ID is the thing deciding the language.
    ///
    /// False until a model has actually loaded, which is what makes a missing
    /// download degrade to the old confidence-based routing rather than to no
    /// routing at all.
    public private(set) var isLanguageIDActive = false

    public init(settings: Settings = .shared,
                modelStore: WhisperModelStore = .shared) {
        self.settings = settings
        self.modelStore = modelStore
        var configuration = LanguageRouter.Configuration()
        configuration.scriptPreference = settings.scriptPreference
        let lexicon = RegisterLexicon.loadDefault()
        self.lexicon = lexicon
        self.router = LanguageRouter(configuration: configuration, lexicon: lexicon)
        watchModelInstallations()
    }

    /// Keeps `isWhisperAvailable` honest for the life of the process.
    ///
    /// Every event the store emits is worth re-checking on: it publishes on
    /// install, on delete and on cancel, and the answer is a cheap filesystem
    /// size check either way.
    private func watchModelInstallations() {
        modelWatchTask = Task { [weak self] in
            guard let store = self?.modelStore else { return }
            for await _ in await store.progressUpdates() {
                guard let self else { return }
                let available = WhisperEngine.isAvailable
                if available != self.isWhisperAvailable { self.isWhisperAvailable = available }
            }
        }
    }

    // MARK: Live transcription

    /// Creates the capture buffer synchronously, before any `await`.
    ///
    /// Separate from `start()` because `start()` has to await asset checks and
    /// model loading, which takes long enough that the opening words of a
    /// meeting would fall on the floor. Arming the ring first means audio
    /// accumulates from the instant recording begins and the drain loop picks
    /// up the backlog once the engines are ready; the ring holds eight
    /// seconds, which is ample cover for that startup.
    @discardableResult
    public func armFeed() -> Bool {
        guard feed == nil else { return true }
        do {
            let feed = try TranscriptionAudioFeed()
            feed.setEnabled(true)
            self.feed = feed
            capturedFeed.withLockUnchecked { $0 = feed }
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Starts live transcription alongside a recording.
    ///
    /// Deliberately tolerant of a missing whisper model: English still works,
    /// and the UI says why Hindustani is coming back romanized rather than
    /// refusing to transcribe at all.
    public func start(source: AudioSource = .mixed) async {
        guard state == .idle else { return }
        guard #available(macOS 26, iOS 26, *) else {
            state = .unavailable
            lastError = "Live transcription needs macOS 26 or later."
            return
        }
        state = .preparing
        lastError = nil
        statusMessage = nil
        self.source = source
        segments = []
        volatileSegment = nil
        whisperMissedSome = false
        metrics = Metrics()
        recentContext = [:]
        recogniserRestarts = 0
        history.reset()
        guard armFeed() else {
            state = .idle
            return
        }
        // Language ID first, and awaited rather than backgrounded. The model is
        // 75 MB and loads in about 80 ms warm, against the 574 MB transcription
        // model's several seconds — and unlike whisper, which is not needed until
        // the first Hindustani utterance, this is needed for the first *second*
        // of audio. Starting without it would route the opening of the recording
        // on the slow signal it exists to replace.
        statusMessage = "Loading the language detector…"
        await prepareLanguageID()
        resetRouter()

        // Named rather than silent, because this step can block on something
        // outside the app entirely. `AssetInventory` reservations are a
        // five-slot machine-wide budget that leaks across processes, so a
        // second copy of Scribe, a verification harness, or any other app using
        // the Speech framework can hold this here for as long as it likes. A
        // `.preparing` state with nothing beside it is indistinguishable from a
        // hang — and this app has a history of failures that looked exactly
        // like success, so an unexplained wait is a failure mode in its own
        // right.
        statusMessage = "Reserving speech resources…"
        let apple = AppleSpeechEngine(locale: Locale(identifier: "en_US"),
                                      source: source,
                                      contextualStrings: englishVocabulary)
        do {
            try await apple.prepare(languages: [Locale(identifier: "en_US")])
        } catch {
            state = .idle
            statusMessage = nil
            lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }
        statusMessage = nil
        appleEngine = apple

        // English starts flowing before whisper is ready, deliberately.
        // Mapping the 574 MB model takes several seconds cold, and doing it
        // before opening the pipeline meant the recogniser began its life
        // several seconds behind the audio and never fully caught up — the
        // first language switch was reported five to seven seconds after the
        // speech that caused it. Whisper only matters for the first
        // *Hindustani* utterance, which is essentially never in the opening
        // second of a meeting, so it loads in the background.
        startDrainLoop(analyzerFormat: await apple.negotiatedFormat)
        startAppleResultLoop(apple)
        startLanguageIDConsumer()
        state = .running
        loadWhisperInBackground()
        startFollowing()
    }

    /// Builds the router from settings and the current language-ID availability.
    ///
    /// One place rather than three: the live path, the file path and the initial
    /// state all have to agree about whether acoustic routing is on, and they
    /// previously drifted because each assembled its own configuration.
    private func resetRouter() {
        var configuration = LanguageRouter.Configuration()
        configuration.scriptPreference = settings.scriptPreference
        configuration.agreementsRequired = settings.languageSwitchAgreements
        configuration.usesAcousticRouting = isLanguageIDActive
        lexicon = RegisterLexicon.loadDefault()
        router = LanguageRouter(configuration: configuration, lexicon: lexicon)
        committedLanguage = router.committedLanguage
        windower = LanguageIDWindower()
        recentVotes = []
        lastVoteOnset = nil
    }

    // MARK: Acoustic language ID

    /// Loads the language-ID model if it is on disk, and otherwise arranges for
    /// it to be.
    ///
    /// Awaited from `start()`, so it must be fast: loading `tiny` measures 0.14 s.
    /// Fetching it does not happen here — a 74 MB download on a slow connection
    /// would hold up the start of a recording for minutes, which is a far worse
    /// outcome than one meeting routed on the older, slower signal.
    private func prepareLanguageID() async {
        #if os(iOS)
        // Compiled, tested, and off.
        //
        // Acoustic language ID earns its keep by running whisper `tiny` over a
        // 1.5 s window every 0.15 s, continuously, for the length of a meeting.
        // That is a sustained inference load whose entire purpose is to cut
        // *live* routing latency from 4.8 s to 1.3 s — and live transcription
        // is off on iOS, so on a phone it would be paying a two-hour thermal
        // and battery cost for a latency figure nothing reads. The
        // post-recording pass routes over the finished file, where the slower
        // confidence signal reaches the same answer and no one is waiting.
        //
        // It would also want Metal every 150 ms, which a backgrounded app
        // cannot have, and a 74 MB download to get started.
        //
        // `LanguageRouter` falls back to Apple's confidence signal on its own
        // when this is inactive, which is the same path a Mac with no
        // language-ID model downloaded takes.
        isLanguageIDActive = false
        return
        #else
        if languageID != nil { isLanguageIDActive = true; return }
        // Every exit from here is logged, and at a level that survives.
        //
        // A silent fall back to English-only is the specific failure this app
        // must never have, and it had it: whichever branch below was taken, the
        // only trace was an `.info` line, which the unified log does not persist
        // and evicts from memory within minutes. By the time anyone thought to
        // look, `log show` was empty and the failure was invisible.
        guard let model = await installedLanguageIDModel() else {
            isLanguageIDActive = false
            log.error("""
                no language-ID model installed (wanted \
                \(self.settings.languageIDModelID, privacy: .public)); routing falls back to \
                Apple's confidence signal and Hindustani may be tagged as English
                """)
            fetchLanguageIDModelInBackground()
            return
        }
        guard let url = await modelStore.installedURL(for: model) else {
            isLanguageIDActive = false
            log.error("""
                language-ID model \(model.id, privacy: .public) is present but not the \
                expected \(model.byteCount, privacy: .public) bytes; refusing to load a \
                truncated model, routing falls back to Apple's confidence signal
                """)
            return
        }
        let identifier = AcousticLanguageIdentifier(model: model, modelURL: url)
        do {
            try await identifier.prepare()
        } catch {
            log.error("""
                language-ID model \(model.id, privacy: .public) failed to load from \
                \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public) \
                — routing falls back to Apple's confidence signal
                """)
            statusMessage = "Language switching will use the slower confidence signal: "
                          + error.localizedDescription
            isLanguageIDActive = false
            return
        }
        languageID = identifier
        isLanguageIDActive = true
        log.notice("""
            acoustic language ID active: \(model.id, privacy: .public) from \
            \(url.lastPathComponent, privacy: .public)
            """)
        #endif
    }

    private func installedLanguageIDModel() async -> LanguageIDModel? {
        await modelStore.resolvedLanguageIDModel(preferring: settings.languageIDModelID)
    }

    /// Fetches the language-ID model for *next* time.
    ///
    /// Deliberately does not activate it mid-recording. The router's evidence
    /// source is fixed when it is built, and swapping it halfway through would
    /// mean one transcript whose first half was routed on confidence and whose
    /// second half was routed acoustically, with two different hysteresis rules
    /// and no way to describe the result honestly. Finishing this recording on the
    /// signal it started with is the more defensible outcome.
    ///
    /// The download is gated on a transcription model already being installed.
    /// That is not timidity about 74 MB: it means the user has already chosen to
    /// let this app fetch weights from that host, so doing it again for a file an
    /// eighth the size continues a decision rather than making a new one for them.
    private func fetchLanguageIDModelInBackground() {
        guard settings.automaticallyFetchLanguageIDModel, WhisperEngine.isAvailable else {
            note("no language-ID model installed; routing on Apple's confidence instead")
            statusMessage = "Language switching is using Apple's confidence signal, which is "
                          + "about three seconds slower. Download the language-detection "
                          + "model to speed it up."
            return
        }
        guard languageIDLoadTask == nil else { return }
        let wanted = LanguageIDModel.model(id: settings.languageIDModelID) ?? .tiny
        note("fetching \(wanted.displayName) (\(wanted.formattedSize)) for faster switching")
        statusMessage = "Language switching is using the slower confidence signal while the "
                      + "\(wanted.formattedSize) language-detection model downloads."
        languageIDLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.modelStore.download(wanted)
                await MainActor.run {
                    self.statusMessage = "Language-detection model installed; the next recording "
                                       + "will switch languages about three seconds sooner."
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    self.log.error("language-ID download failed: \(error.localizedDescription)")
                    self.statusMessage = "Could not fetch the language-detection model, so "
                                       + "language switching will stay on the slower signal."
                }
            }
        }
    }

    /// Serial consumer for language-ID windows.
    ///
    /// A separate task rather than an inline `await` in the drain loop, because
    /// the drain loop's other job is feeding the transcriber and a 33 ms stall
    /// every 150 ms would be taken directly out of how live English feels.
    ///
    /// The queue depth is the interesting part, and it used to be three.
    ///
    /// The reasoning behind three was that a stale window is worthless, because
    /// its answer is about a moment that has passed — which is true of the
    /// *hysteresis*, and false of the other thing votes are used for. Each
    /// finalised utterance is tagged from the windows overlapping its own time
    /// range, and Apple's finals lag their audio by up to three seconds, so
    /// tagging does not want the freshest vote, it wants the vote for that
    /// utterance. A dropped window is a permanent hole in the evidence.
    ///
    /// On synthetic clips the queue never filled: `tiny` measured 33 ms idle and
    /// 55 ms alongside the large model, against a window every 150 ms. On a real
    /// meeting it measured 146 ms, because real audio has far more Hindustani in
    /// it and therefore far more contention for Metal from the 574 MB model.
    /// At 146 ms against a 150 ms hop the queue sits permanently near full and
    /// every whisper batch overflows it. Measured over 140 s of the recording
    /// that prompted this: 505 windows offline, 388 live, and 45% of utterances
    /// with no covering vote at all.
    ///
    /// So the depth is now sized to ride out a whisper batch — 32 windows is
    /// 4.8 s at the shipping hop — and what degrades under load is switch
    /// latency, which is measured and reported, rather than coverage, which was
    /// silently destroyed. The memory is bounded and small: a window is 1.5 s of
    /// 16 kHz mono Float32, so 96 kB, and a full queue is 3 MB.
    private static let languageIDQueueDepth = 32

    private func startLanguageIDConsumer() {
        guard let identifier = languageID else { return }
        let (stream, continuation) = AsyncStream<LanguageIDWindower.Window>
            .makeStream(bufferingPolicy: .bufferingNewest(Self.languageIDQueueDepth))
        languageIDWindows = continuation
        languageIDConsumer = Task { [weak self] in
            for await window in stream {
                guard let self else { return }
                await self.identifyAndApply(window, using: identifier)
            }
        }
    }

    /// Waits for every queued window to be identified and its vote applied.
    ///
    /// The stream is closed first, because a `for await` over a live continuation
    /// never ends and awaiting the consumer would hang.
    private func drainLanguageIDQueue() async {
        guard languageIDWindows != nil || languageIDConsumer != nil else { return }
        languageIDWindows?.finish()
        languageIDWindows = nil
        _ = await languageIDConsumer?.value
        languageIDConsumer = nil
    }

    private func identifyAndApply(_ window: LanguageIDWindower.Window,
                                  using identifier: AcousticLanguageIdentifier) async {
        do {
            let verdict = try await identifier.identify(samples: window.samples,
                                                        startMediaTime: window.startMediaTime)
            applyAcousticVote(verdict, window: window)
        } catch is CancellationError {
            return
        } catch {
            log.error("language ID failed: \(error.localizedDescription)")
        }
    }

    private func applyAcousticVote(_ verdict: AcousticLanguageIdentifier.Verdict,
                                   window: LanguageIDWindower.Window) {
        metrics.languageIDWindows += 1
        metrics.languageIDLastSeconds = verdict.inferenceSeconds
        metrics.languageIDTotalSeconds += verdict.inferenceSeconds
        if let origin = mediaTimeOrigin {
            let expected = origin.addingTimeInterval(window.endMediaTime)
            metrics.languageIDLagTotalSeconds += max(0, Date().timeIntervalSince(expected))
        }

        let vote = LanguageRouter.AcousticVote(
            windowStartMediaTime: window.startMediaTime,
            windowEndMediaTime: window.endMediaTime,
            englishProbability: verdict.englishProbability,
            familyMass: verdict.familyMass,
            englishMass: verdict.englishMass,
            voicedSeconds: window.voicedSeconds,
            cumulativeVoicedSeconds: window.cumulativeVoicedSeconds)

        // A new utterance closes any challenge still open from the previous one.
        // Two stretches of speech either side of a pause are not one run of
        // evidence, and treating them as one would let a challenger accumulate
        // across an arbitrary silence.
        if let previous = lastVoteOnset, window.speechOnsetMediaTime > previous + 1e-6 {
            router.endAcousticUtterance()
        }
        lastVoteOnset = window.speechOnsetMediaTime

        recentVotes.append(vote)
        if recentVotes.count > Self.voteHistoryLimit {
            recentVotes.removeFirst(recentVotes.count - Self.voteHistoryLimit)
        }

        let decision = router.observe(vote)
        if decision.isAbstention { metrics.languageIDAbstentions += 1 }
        committedLanguage = decision.committedLanguage
        reportLanguageIDHealth()
        guard decision.didCommitSwitch else { return }

        let previous = metrics.switches.last?.to ?? TranscriptLanguage.english.displayName
        let processingLag: TimeInterval
        if let origin = mediaTimeOrigin {
            processingLag = max(0, Date().timeIntervalSince(
                origin.addingTimeInterval(window.endMediaTime)))
        } else {
            processingLag = 0
        }
        metrics.switches.append(Metrics.LanguageSwitch(
            from: previous,
            to: decision.committedLanguage.displayName,
            speakerSwitchedAtMediaTime: decision.challengerStartMediaTime ?? window.startMediaTime,
            committedAtMediaTime: window.endMediaTime,
            speechSecondsToCommit: decision.challengerVoicedSeconds,
            processingLagSeconds: processingLag,
            trigger: "languageID"))
        note(String(format: "switch %.2fs: %@", window.endMediaTime, decision.rationale))
        log.notice("""
            committed \(previous, privacy: .public) -> \
            \(decision.committedLanguage.displayName, privacy: .public) at \
            \(String(format: "%.2f", window.endMediaTime), privacy: .public)s media, \
            \(String(format: "%.2f", decision.challengerVoicedSeconds), privacy: .public)s voiced, \
            lag \(String(format: "%.2f", processingLag), privacy: .public)s
            """)
        lastRoutingRationale = decision.rationale
    }

    /// Reports the health of the language pipeline while a recording runs.
    ///
    /// Once every `languageIDReportInterval` votes rather than per vote: seven a
    /// second would be noise, and the numbers that matter are rates. Deliberately
    /// at `.notice` so it is in `log show` after the fact — the whole reason this
    /// failure went undiagnosed is that the interesting lines were `.info` and
    /// therefore gone.
    private static let languageIDReportInterval = 200

    private func reportLanguageIDHealth() {
        let windows = metrics.languageIDWindows
        guard windows > 0, windows % Self.languageIDReportInterval == 0 else { return }
        let produced = max(1, metrics.languageIDWindowsProduced)
        log.notice("""
            language ID: \(windows, privacy: .public) inferred of \
            \(self.metrics.languageIDWindowsProduced, privacy: .public) produced \
            (\(self.metrics.languageIDWindowsDropped, privacy: .public) dropped, \
            \(100 * self.metrics.languageIDWindowsDropped / produced, privacy: .public)%), \
            \(self.metrics.languageIDAbstentions, privacy: .public) abstained, \
            mean \(String(format: "%.0f", self.metrics.languageIDMeanSeconds * 1000), privacy: .public) ms, \
            lag \(String(format: "%.0f", self.metrics.languageIDMeanLagSeconds * 1000), privacy: .public) ms, \
            committed \(self.committedLanguage.displayName, privacy: .public), \
            \(self.metrics.languageIDUncoveredSegments, privacy: .public) uncovered segments
            """)
    }

    /// The acoustic verdict for one utterance's own time range.
    ///
    /// Overlap-weighted rather than nearest-window, because a 0.9 s phrase can be
    /// covered by half a dozen 1.5 s windows and the ones that overlap it most
    /// should count most. Abstaining windows are excluded by the router's own
    /// rule, so the tagger and the hysteresis cannot disagree about what counts
    /// as evidence.
    private func acousticFamily(from start: TimeInterval,
                                to end: TimeInterval)
        -> (family: LanguageRouter.Family, confidence: Double, isNearby: Bool)? {
        guard isLanguageIDActive, end > start else { return nil }
        var weightedEnglish = 0.0
        var weightedMargin = 0.0
        var weight = 0.0
        for vote in recentVotes where router.isInformative(vote) {
            let overlap = min(end, vote.windowEndMediaTime) - max(start, vote.windowStartMediaTime)
            guard overlap > 0 else { continue }
            weightedEnglish += vote.englishProbability * overlap
            weightedMargin += vote.margin * overlap
            weight += overlap
        }
        if weight > 0 {
            let english = weightedEnglish / weight
            return (english >= 0.5 ? .english : .hindustani, weightedMargin / weight, false)
        }
        return nearestAcousticFamily(from: start, to: end)
    }

    /// The fallback when no informative window overlaps an utterance at all.
    ///
    /// This case is common on real speech and was previously handled by giving
    /// up: the utterance was tagged with whatever the committed language
    /// happened to be, flagged ambiguous, and given a language confidence of
    /// zero. Measured on a real 7:25 meeting, that was 50% of all utterances —
    /// and because the committed language starts as English and only moves on
    /// acoustic evidence, "no evidence" resolved to "English" for half the
    /// transcript, silently, including for Urdu speech.
    ///
    /// Using the nearest informative window instead is strictly better founded
    /// than that, which is the whole argument for it. The committed language is
    /// evidence from an arbitrarily distant past — possibly minutes earlier —
    /// whereas this is evidence from a bounded distance away, reported at
    /// reduced confidence and still flagged so the user can see it was inferred
    /// rather than heard.
    ///
    /// The bound is one window length either side. Beyond that the nearest vote
    /// stops being about the same stretch of speech, and falling back to the
    /// committed language really is the honest answer.
    private func nearestAcousticFamily(from start: TimeInterval, to end: TimeInterval)
        -> (family: LanguageRouter.Family, confidence: Double, isNearby: Bool)? {
        var best: (vote: LanguageRouter.AcousticVote, distance: TimeInterval)?
        for vote in recentVotes where router.isInformative(vote) {
            let distance = vote.windowStartMediaTime > end
                ? vote.windowStartMediaTime - end
                : start - vote.windowEndMediaTime
            guard distance <= Self.nearestVoteReach else { continue }
            if best == nil || distance < best!.distance { best = (vote, distance) }
        }
        guard let best else { return nil }
        // Confidence decays linearly with distance, reaching zero at the edge of
        // the reach, so a vote from 1.4 s away is not presented as if it had
        // covered the words.
        let decay = max(0, 1 - best.distance / Self.nearestVoteReach)
        return (best.vote.family, best.vote.margin * decay, true)
    }

    /// How far from an utterance a window may sit and still be evidence about
    /// it: one window length, matching the windower's own geometry.
    private static let nearestVoteReach: TimeInterval = 1.5

    private func loadWhisperInBackground() {
        // Nothing to gain from mapping 574 MB for a GPU that has been taken
        // away; the context would be CPU-backed and too slow to keep up with a
        // live recording anyway.
        guard isGPUPermitted, settings.transcriptionEngine.usesWhisper else { return }
        whisperLoadTask?.cancel()
        whisperLoadTask = Task { [weak self] in
            guard let self else { return }
            let preferred = self.settings.whisperModelID
            guard let model = await self.modelStore.resolvedModel(preferring: preferred),
                  let url = await self.modelStore.installedURL(for: model) else {
                await MainActor.run {
                    self.statusMessage = "No whisper model is downloaded, so Urdu and Hindi will "
                                       + "come back romanized rather than in native script."
                }
                return
            }
            let source = self.source
            let whisper = WhisperEngine(model: model, modelURL: url, source: source)
            do {
                try await whisper.prepare(languages: [])
            } catch {
                await MainActor.run {
                    self.log.error("whisper unavailable: \(error.localizedDescription)")
                    self.statusMessage = "Urdu and Hindi will stay romanized: "
                                       + error.localizedDescription
                }
                return
            }
            guard !Task.isCancelled else {
                await whisper.teardown()
                return
            }
            await MainActor.run { self.attach(whisper) }
        }
    }

    private func attach(_ whisper: WhisperEngine) {
        guard [.running, .preparing, .finishing].contains(state) else {
            Task { await whisper.teardown() }
            return
        }
        whisperEngine = whisper
        // Any Hindustani heard while the model was still loading is still
        // sitting in the transcript as romanized Apple text, and its audio is
        // still in the history window, so it can be corrected now rather than
        // left as the one romanized patch at the top of the meeting.
        correctOutstandingRomanizedSegments(using: whisper)
    }

    // MARK: Whisper writes

    /// Whether some of the last recording has only the quick preview.
    public private(set) var whisperMissedSome = false
    /// How far Whisper has read. Everything before is its own words.
    private var whisperReadUpTo: TimeInterval = 0
    private var followTask: Task<Void, Never>?

    private func startFollowing() {
        guard settings.transcriptionEngine == .whisperOnly else { return }
        followTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                await self?.followOnce()
            }
        }
    }

    /// Reads up to the last pause, if there is enough to read.
    ///
    /// - Returns: whether there may be more.
    @discardableResult
    private func followOnce(toTheEnd: Bool = false) async -> Bool {
        guard let engine = whisperEngine else { return false }
        let from = max(whisperReadUpTo, history.earliestMediaTime)
        // It fell so far behind that sound went by unread. The preview is still there for
        // that stretch, and the recording is read again when the meeting is over.
        if from > whisperReadUpTo + 0.5, whisperReadUpTo > 0 || from > 5 { whisperMissedSome = true }
        guard let heard = history.slice(from: from, to: history.latestMediaTime, padding: 0),
              let cut = WhisperFollow.cut(WhisperReader.loudness(heard.samples), hop: WhisperReader.hop, toTheEnd: toTheEnd) else { return false }
        let samples = Array(heard.samples.prefix(Int(cut * TranscriptionAudioFormat.sampleRate)))
        let reader = WhisperReader(engine: engine, detector: languageID, vocabulary: settings.vocabulary, script: settings.scriptPreference, source: source, pinned: pinnedLanguage,
                                   witness: Self.witness(segments))
        let startedAt = Date()
        let lines: [TranscriptSegment]
        do { lines = try await reader.read(samples, from: heard.startMediaTime) } catch is CancellationError { return false } catch {
            // The preview stays for this stretch, and the next one is tried.
            log.error("whisper could not read \(Int(cut), privacy: .public)s: \(error.localizedDescription, privacy: .public)")
            lines = []
        }
        guard !Task.isCancelled || toTheEnd else { return false }
        segments = WhisperFollow.placing(lines, over: segments, in: heard.startMediaTime...heard.startMediaTime + cut)
        whisperReadUpTo = heard.startMediaTime + cut
        metrics.whisperInferences += 1
        metrics.whisperLastSeconds = Date().timeIntervalSince(startedAt)
        metrics.whisperTotalSeconds += metrics.whisperLastSeconds
        return true
    }

    private func correctOutstandingRomanizedSegments(using whisper: WhisperEngine) {
        guard settings.transcriptionEngine == .dualRouted else { return }
        let outstanding = segments.filter { segment in
            guard let language = segment.language, language.isHindustani else { return false }
            return !segment.isInNativeScript && !segment.isLanguageOverridden
        }
        for segment in outstanding {
            guard let language = segment.language else { continue }
            enqueueForWhisper(segment, language: language, engine: whisper)
        }
        flushWhisperBatch(engine: whisper)
    }

    /// Called from the capture callback. Realtime-safe: the feed does nothing
    /// here but downmix into a preallocated ring.
    public nonisolated func consumeCaptureFrames(_ samples: UnsafePointer<Float>,
                                                 frames: Int,
                                                 channels: Int) {
        // The pointer is only valid for the duration of this call, so it is
        // read here rather than captured into the locked closure — the lock
        // only guards the reference to the feed.
        guard let feed = capturedFeed.withLockUnchecked({ $0 }) else { return }
        feed.append(samples, frames: frames, channels: channels)
    }

    /// Mirror of `feed` reachable without hopping to the main actor, because
    /// the audio callback cannot afford an actor hop.
    private nonisolated let capturedFeed = OSAllocatedUnfairLock<TranscriptionAudioFeed?>(initialState: nil)

    public func setPaused(_ paused: Bool) {
        feed?.setEnabled(!paused)
    }

    private func startDrainLoop(analyzerFormat: AVAudioFormat?) {
        guard feed != nil else { return }
        let format = analyzerFormat ?? TranscriptionAudioFormat.int16Mono
        let engine = appleEngine
        drainTask = Task { [weak self] in
            // 100 ms is short enough that volatile results still feel live and
            // long enough that the conversion cost is negligible.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                // Language ID first, and from its own un-blocked view of the
                // converted audio. The transcriber's side of this only yields
                // once half a second has accumulated, and waiting for that would
                // add up to 0.5 s to every language decision — a third of the
                // whole budget, spent queueing.
                self.pumpLanguageID()
                guard let chunk = self.drainChunk() else { continue }
                self.recordHistory(chunk)
                guard let engine else { continue }
                await Self.feed(chunk, to: engine, format: format)
            }
        }
    }

    /// Largest single `AnalyzerInput` handed to the transcriber.
    ///
    /// Not a tuning knob — an oversized input is mishandled. Audio
    /// accumulates in the capture ring while the engines start up, which for
    /// a cold 574 MB model load is around nine seconds, and submitting that
    /// backlog as one buffer made the transcriber emit results for only the
    /// first three seconds and then go silent for the rest of the recording.
    /// A smaller warm-start backlog was merely dropped instead. Slicing the
    /// backlog into half-second inputs, the cadence the streaming case
    /// naturally produces, makes both cases behave.
    private static let maximumAnalyzerInputSeconds: TimeInterval = 0.5


    private static func feed(_ chunk: TranscriptionAudioFeed.Chunk,
                             to engine: any TranscriptionEngine,
                             format: AVAudioFormat) async {
        let rate = TranscriptionAudioFormat.sampleRate
        let stride = Int(rate * maximumAnalyzerInputSeconds)
        var offset = 0
        while offset < chunk.samples.count {
            let end = min(offset + stride, chunk.samples.count)
            let slice = Array(chunk.samples[offset..<end])
            if let buffer = AudioBufferBridge.int16Buffer(from: slice, format: format) {
                await engine.consume(buffer,
                                     at: CMTime(seconds: chunk.startMediaTime + Double(offset) / rate,
                                                preferredTimescale: 16_000))
            }
            offset = end
        }
    }

    private func drainChunk() -> TranscriptionAudioFeed.Chunk? {
        guard let feed else { return nil }
        metrics.droppedAudioFrames = feed.droppedFrameCount
        return feed.drain()
    }

    /// Moves newly converted audio into the windower and queues whatever
    /// windows that completed.
    private func pumpLanguageID() {
        guard isLanguageIDActive, let feed, let continuation = languageIDWindows else { return }
        guard let chunk = feed.drainForLanguageID() else { return }
        for window in windower.append(chunk.samples, startMediaTime: chunk.startMediaTime) {
            metrics.languageIDWindowsProduced += 1
            // The yield result is the only place the loss is observable. It was
            // discarded, which is why a quarter of a real meeting's windows
            // could go missing with nothing to show for it.
            if case .dropped = continuation.yield(window) {
                metrics.languageIDWindowsDropped += 1
                if metrics.languageIDWindowsDropped == 1 {
                    log.error("""
                        language-ID inference is not keeping up: dropping windows at \
                        \(String(format: "%.0f", self.metrics.languageIDMeanSeconds * 1000), privacy: .public) ms \
                        a window against a 150 ms hop. Language tagging will have holes.
                        """)
                }
            }
        }
    }

    private func recordHistory(_ chunk: TranscriptionAudioFeed.Chunk) {
        // Anchored on the first chunk rather than at start-up, and offset by
        // how much media it represents. Media time zero is the first captured
        // sample, which is not the moment the ring opened: the system-audio
        // tap spends a second or two building its aggregate device first, and
        // treating those seconds as elapsed made every lag measurement wrong
        // by that much.
        if mediaTimeOrigin == nil {
            mediaTimeOrigin = Date()
                .addingTimeInterval(-(chunk.startMediaTime + chunk.duration))
        }
        history.append(chunk.samples, startMediaTime: chunk.startMediaTime)
        metrics.audioSecondsFed += chunk.duration
        metrics.analyzerInputs += 1
    }

    private func startAppleResultLoop(_ engine: any TranscriptionEngine) {
        appleResultsTask = Task { [weak self] in
            let stream = await engine.results()
            for await segment in stream {
                guard let self else { return }
                await self.handleAppleSegment(segment)
            }
            guard let self else { return }
            await self.handleResultStreamEnded(engine)
        }
    }

    /// Reacts to the recogniser's result stream closing.
    ///
    /// If it closes while a recording is still running, transcription has died
    /// and every later word would be silently missing. Recovering matters more
    /// than diagnosing: the analyzer is rebuilt and feeding resumes, at the
    /// cost of losing whatever was in flight.
    private func handleResultStreamEnded(_ engine: any TranscriptionEngine) async {
        guard state == .running else { return }
        var reason = "the recogniser stopped without reporting an error"
        if #available(macOS 26, iOS 26, *), let apple = engine as? AppleSpeechEngine,
           let failure = await apple.lastCollectorFailure {
            reason = failure
        }
        note("recogniser stream ended at \(String(format: "%.2f", metrics.audioSecondsFed))s: \(reason)")
        log.error("transcription stream ended early: \(reason, privacy: .public)")
        await restartRecogniser(reason: reason)
    }

    /// Number of times the recogniser has been rebuilt during this recording.
    /// Bounded, because a rebuild loop that fails instantly would spin.
    private var recogniserRestarts = 0
    private static let maximumRecogniserRestarts = 6

    private func restartRecogniser(reason: String) async {
        guard state == .running else { return }
        guard recogniserRestarts < Self.maximumRecogniserRestarts else {
            lastError = "Live transcription stopped and could not be restarted: \(reason)"
            return
        }
        recogniserRestarts += 1
        statusMessage = "Restarting live transcription…"

        drainTask?.cancel()
        drainTask = nil
        appleResultsTask = nil
        if let old = appleEngine { await old.teardown() }
        appleEngine = nil

        guard #available(macOS 26, iOS 26, *) else { return }
        let replacement = AppleSpeechEngine(locale: Locale(identifier: "en_US"),
                                      source: source,
                                      contextualStrings: englishVocabulary)
        do {
            try await replacement.prepare(languages: [Locale(identifier: "en_US")])
        } catch {
            lastError = "Live transcription stopped and could not be restarted: "
                      + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return
        }
        appleEngine = replacement
        startAppleResultLoop(replacement)
        startDrainLoop(analyzerFormat: await replacement.negotiatedFormat)
        note("recogniser restarted (attempt \(recogniserRestarts))")
        statusMessage = nil
    }

    // MARK: Routing

    private func handleAppleSegment(_ segment: TranscriptSegment) async {
        metrics.appleResults += 1
        if segment.isFinal {
            note(String(format: "final %.2f-%.2fs conf=%@ \"%@\"",
                        segment.startMediaTime, segment.endMediaTime,
                        segment.confidence.map { String(format: "%.3f", $0) } ?? "nil",
                        segment.text))
        }

        guard segment.isFinal else {
            // Volatile: publish immediately under the committed language so
            // the user sees words appear as they are spoken, and do not let it
            // touch the hysteresis state.
            volatileSegment = TranscriptSegment(
                id: segment.id,
                text: segment.text,
                startMediaTime: segment.startMediaTime,
                endMediaTime: segment.endMediaTime,
                localeIdentifier: committedLanguage.localeIdentifier,
                confidence: segment.confidence,
                languageConfidence: nil,
                isLanguageAmbiguous: false,
                source: segment.source,
                isFinal: false,
                engineIdentifier: segment.engineIdentifier)
            return
        }

        volatileSegment = nil

        // A final result with no confidence attribute carries no language
        // evidence at all. Substituting a plausible number would be inventing
        // the signal the whole design rests on, so it is passed through as
        // zero-token weak evidence and the router keeps its committed state.
        let hasConfidence = segment.confidence != nil
        let acoustic = acousticFamily(from: segment.startMediaTime, to: segment.endMediaTime)
        if isLanguageIDActive {
            if acoustic == nil {
                metrics.languageIDUncoveredSegments += 1
            } else if acoustic?.isNearby == true {
                metrics.languageIDNearbySegments += 1
            }
        }
        let observation = LanguageRouter.Observation(
            id: segment.id,
            meanConfidence: segment.confidence ?? 0,
            tokenCount: hasConfidence
                ? segment.text.split(whereSeparator: \.isWhitespace).count
                : 0,
            text: segment.text,
            startMediaTime: segment.startMediaTime,
            endMediaTime: segment.endMediaTime,
            source: segment.source,
            acousticFamily: acoustic?.family,
            acousticConfidence: acoustic?.confidence ?? 0)
        let decision = router.classify(observation)
        committedLanguage = decision.committedLanguage
        lastRoutingRationale = decision.rationale

        // Switches are timed off the acoustic path when it is running. Doing
        // both would double-count them, and the confidence path's own numbers
        // describe a decision it is no longer making.
        if !isLanguageIDActive {
            recordSwitchMetrics(decision, observation: observation)
        }

        var finalised = segment
        finalised.localeIdentifier = decision.language.localeIdentifier
        finalised.languageConfidence = decision.languageConfidence
        finalised.isLanguageAmbiguous = decision.isAmbiguous
        // The preview runs behind, and Whisper may have written this already.
        if settings.transcriptionEngine == .whisperOnly, !WhisperFollow.isWanted(finalised, beside: segments, readUpTo: whisperReadUpTo) { return }
        insert(finalised)

        if settings.transcriptionEngine == .dualRouted, decision.needsWhisper, let whisper = whisperEngine {
            enqueueForWhisper(finalised, language: decision.language, engine: whisper)
        } else {
            // English ends any Hindustani run, so the batch goes now rather
            // than waiting for the next Hindustani phrase that may never come.
            flushWhisperBatch(engine: whisperEngine)
        }
    }

    /// Times each committed switch two ways, because "latency" here is two
    /// different things and conflating them would overstate the result.
    private func recordSwitchMetrics(_ decision: LanguageRouter.Decision,
                                     observation: LanguageRouter.Observation) {
        if decision.isProvisional, pendingSwitchStart == nil {
            pendingSwitchStart = (decision.language, observation.startMediaTime)
        } else if !decision.isProvisional, !decision.didCommitSwitch {
            pendingSwitchStart = nil
        }

        guard decision.didCommitSwitch else { return }
        let challengerStart = pendingSwitchStart?.mediaTime ?? observation.startMediaTime
        let processingLag: TimeInterval
        if let origin = mediaTimeOrigin {
            let expected = origin.addingTimeInterval(observation.endMediaTime)
            processingLag = max(0, Date().timeIntervalSince(expected))
        } else {
            processingLag = 0
        }
        let previous = metrics.switches.last?.to ?? TranscriptLanguage.english.displayName
        metrics.switches.append(Metrics.LanguageSwitch(
            from: previous,
            to: decision.language.displayName,
            speakerSwitchedAtMediaTime: challengerStart,
            committedAtMediaTime: observation.endMediaTime,
            speechSecondsToCommit: max(0, observation.endMediaTime - challengerStart),
            processingLagSeconds: processingLag,
            trigger: "appleConfidence"))
        pendingSwitchStart = nil
    }

    private func appendContext(_ text: String, language: TranscriptLanguage) {
        var existing = recentContext[language] ?? []
        existing.append(text)
        if existing.count > 2 { existing.removeFirst() }
        recentContext[language] = existing
    }

    /// Whisper's `initial_prompt` for a given language.
    ///
    /// Two rules, both learned the hard way. Only same-language text is ever
    /// used, because a cross-script prompt makes whisper answer in the
    /// prompt's script. And when there is no same-language history yet, a
    /// short fixed sentence *in the target script* is used instead of nothing:
    /// it anchors the orthography for the very first utterance of a language,
    /// which is otherwise the one most likely to come back romanized.
    /// `initial_prompt` is never itself emitted, so the anchor cannot leak
    /// into the transcript.
    private func whisperPrompt(for language: TranscriptLanguage,
                               utteranceDuration: TimeInterval) -> String? {
        // The user's own words, in this language's script only. `Vocabulary`
        // filters by script on the way out for exactly this call site: a Latin
        // term reaching an Urdu decode conditions the decoder's orthography and
        // brings the whole recording back romanized.
        let vocabulary = settings.vocabulary.promptFragment(for: language)
        // English needs nothing to fix its script, and the words before are no help: the
        // echo check would take their last three out of whatever is said next.
        if language == .english { return utteranceDuration >= Self.anchorMinimumDuration ? vocabulary : nil }

        if let history = recentContext[language], !history.isEmpty {
            let joined = history.joined(separator: " ")
            // Only useful if it is genuinely in the language's own script;
            // romanized history would reintroduce the bug it exists to avoid.
            if TextScript.classify(joined) == language.script {
                return [vocabulary, joined].compactMap { $0 }.joined(separator: " ")
            }
        }
        // No anchor for very short audio. With little to transcribe, whisper is
        // prone to emitting the prompt as though it had heard it — a
        // single-word utterance came back as "اور ایک اردو", lifted straight
        // out of the anchor. The `language` parameter already forces the
        // script, so the anchor is belt-and-braces that is not worth this risk
        // on a fragment.
        // The same rule covers the vocabulary: on a fragment there is little
        // for whisper to transcribe and a good chance it emits the prompt
        // instead, which with a word list would mean a stray colleague's name
        // appearing as though it had been said.
        guard utteranceDuration >= Self.anchorMinimumDuration else { return nil }
        let anchor: String? = switch language {
        case .urdu, .hindustani: "یہ ایک اردو گفتگو ہے۔"
        case .hindi: "यह एक हिन्दी बातचीत है।"
        case .english: nil
        }
        // Vocabulary first, anchor last, and the order is load-bearing.
        // `strippingPromptEcho` recognises whisper echoing the prompt by
        // matching the prompt's last three words, so the anchor has to stay at
        // the tail. Measured on a 25-second stretch of the stand-up: with the
        // vocabulary appended after the anchor, whisper returned "مجھے ایک اردو
        // گفتگو ہے۔" — the anchor itself, echoed — and the stripper no longer
        // recognised it, because the tail it was looking for had become the
        // last two vocabulary terms.
        let parts = [vocabulary, anchor].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// English vocabulary for Apple's recogniser.
    ///
    /// Only the English list, because the engine built here is an English one.
    /// Passing Urdu terms to it would be noise at best; keeping the lists apart
    /// is the same discipline that protects the whisper path, applied where it
    /// happens to be cheap rather than critical.
    private var englishVocabulary: [String] {
        settings.vocabulary.promptTerms(for: .english)
    }

    private static let anchorMinimumDuration: TimeInterval = 1.2

    /// A run of consecutive same-language phrases waiting to be sent to
    /// whisper as one job.
    private struct WhisperBatch {
        var language: TranscriptLanguage
        var segmentIDs: [UUID]
        var start: TimeInterval
        var end: TimeInterval
        var romanized: [String]
        var source: AudioSource
        var wasAmbiguous: Bool
        /// Whether the last phrase added closed a sentence.
        ///
        /// This, rather than a time gap, is what actually locates utterance
        /// boundaries: the transcriber assigns run time ranges continuously,
        /// so the 0.35 s of silence between two spoken sentences shows up as
        /// two touching ranges with no gap at all. Its punctuation, however,
        /// marks the boundary reliably.
        var endsSentence: Bool
    }

    private var pendingBatch: WhisperBatch?

    /// Longest run of speech sent to whisper in one job.
    ///
    /// Kept modest because long inputs invite whisper's repetition failure
    /// mode: a nine-second batch came back with an earlier sentence emitted a
    /// second time near the end of the window.
    private static let maximumBatchDuration: TimeInterval = 8.0

    /// Sentence-final punctuation across the three scripts in play.
    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else {
            return false
        }
        return ".?!\u{06D4}\u{0964}".contains(last)
    }
    /// A silence at least this long also ends a batch, for speech that runs
    /// on without punctuation.
    private static let batchGapThreshold: TimeInterval = 0.33
    /// Context added either side of a batch before inference.
    ///
    /// Whisper's accuracy drops when an utterance is cut flush against its
    /// first and last phoneme, but every millisecond of padding is also a
    /// millisecond that overlaps the neighbouring batch. With batch edges now
    /// landing in silence, a small amount is enough.
    private static let acousticPadding: TimeInterval = 0.15

    /// Accumulates consecutive same-language phrases and sends them to whisper
    /// as a single job.
    ///
    /// Routing decisions want short units — 1.5 s phrases are what got switch
    /// latency down. Whisper wants long ones. Sending it each phrase
    /// separately was actively harmful: the history slice pads 0.25 s on each
    /// side for acoustic context, so adjacent 1.5 s phrases overlapped by a
    /// third and whisper duly transcribed the shared words twice, producing
    /// output like "اور جلد فیصلہ کرنا چاہیے اور جلد فیصلہ کرنا چاہیے".
    /// Batching removes the overlap entirely, cuts sixteen inferences to four,
    /// and gives the model whole sentences to work with instead of fragments.
    private func enqueueForWhisper(_ segment: TranscriptSegment,
                                   language: TranscriptLanguage,
                                   engine: WhisperEngine) {
        if var batch = pendingBatch {
            let contiguous = batch.language == language
                && !batch.endsSentence
                && segment.startMediaTime - batch.end <= Self.batchGapThreshold
                && segment.endMediaTime - batch.start <= Self.maximumBatchDuration
            if contiguous {
                batch.endsSentence = Self.endsSentence(segment.text)
                batch.segmentIDs.append(segment.id)
                batch.end = segment.endMediaTime
                batch.romanized.append(segment.text)
                batch.wasAmbiguous = batch.wasAmbiguous || segment.isLanguageAmbiguous
                pendingBatch = batch
                return
            }
            flushWhisperBatch(engine: engine)
        }
        pendingBatch = WhisperBatch(language: language,
                                    segmentIDs: [segment.id],
                                    start: segment.startMediaTime,
                                    end: segment.endMediaTime,
                                    romanized: [segment.text],
                                    source: segment.source,
                                    wasAmbiguous: segment.isLanguageAmbiguous,
                                    endsSentence: Self.endsSentence(segment.text))
    }

    private func flushWhisperBatch(engine: WhisperEngine?) {
        guard let batch = pendingBatch else { return }
        pendingBatch = nil
        guard let engine else { return }
        scheduleWhisperCorrection(for: batch, engine: engine)
    }

    /// Sends one batch's audio to whisper and swaps the text in when it comes
    /// back.
    private func scheduleWhisperCorrection(for batch: WhisperBatch,
                                           engine: WhisperEngine) {
        let language = batch.language
        guard let slice = history.slice(from: batch.start, to: batch.end,
                                        padding: Self.acousticPadding) else {
            log.error("audio for \(batch.start)s has already left the history window")
            return
        }
        let utterance = Utterance(samples: slice.samples,
                                  startMediaTime: slice.startMediaTime,
                                  source: batch.source)
        let prompt = whisperPrompt(for: language, utteranceDuration: utterance.duration)
        let alternatePrompt = whisperPrompt(for: language == .hindi ? .urdu : .hindi,
                                            utteranceDuration: utterance.duration)
        let id = batch.segmentIDs[0]
        let replacedIDs = batch.segmentIDs
        let romanized = batch.romanized.joined(separator: " ")
        let wasAmbiguous = batch.wasAmbiguous
        let lexicon = self.lexicon
        metrics.pendingWhisperJobs += 1

        whisperTasks[id] = Task { [weak self] in
            defer { Task { @MainActor [weak self] in self?.finishWhisperJob(id) } }
            do {
                var primary: [TranscriptSegment] = [], elapsed = 0.0, verdict = WhisperWords.Verdict.askAgain
                // A second time with its full attention and nothing suggested to it,
                // when the first answer cannot be right.
                for (hint, full) in [(prompt, false), (nil, true)] where verdict == .askAgain {
                    let run = try await engine.transcribe(utterance, language: language, priorContext: hint, useFullEncoderContext: full)
                    primary = Self.strippingPromptEcho(run.segments, prompt: hint)
                    elapsed += run.inferenceSeconds
                    verdict = WhisperWords.judge(primary.map(\.text).joined(separator: " "), against: language == .english ? romanized : nil, seconds: utterance.duration)
                }
                // The preview stays. It is at least what somebody said.
                guard verdict == .use else { return }
                var chosen = language
                var chosenSegments = primary
                var resolved = false

                let primaryText = primary.map(\.text).joined(separator: " ")
                let primaryScore = lexicon.score(primaryText)
                var trace = String(format: "register %.2f-%.2fs: primary %@ scored %dU/%dH (strength %.2f)",
                                   utterance.startMediaTime, utterance.endMediaTime,
                                   language.badgeLabel, primaryScore.urduMarkers,
                                   primaryScore.hindiMarkers, primaryScore.strength)
                if primaryScore.indicatedLanguage == language,
                   primaryScore.strength >= Self.registerEvidenceThreshold {
                    // whisper's clean native script contained a marker that
                    // Apple's romanization had lost. Question settled.
                    resolved = true
                } else if wasAmbiguous, language.isHindustani,
                          utterance.duration >= Self.confirmatoryDecodeMinimumDuration {
                    // The confirmatory decode. Instead of guessing from the
                    // primary decode's confidence — which is systematically
                    // biased towards Hindi, since Hindi is far better
                    // represented in whisper's training data — the audio is
                    // decoded in the *other* register and that text is scored
                    // too. Sanskritic vocabulary is unmistakable in clean
                    // Devanagari even when it was unrecognisable in Apple's
                    // Latin, and Perso-Arabic vocabulary rendered into
                    // Devanagari matches nothing, so silence here is itself
                    // the answer.
                    trace += "; running confirmatory decode"
                    let alternate: TranscriptLanguage = language == .hindi ? .urdu : .hindi
                    let candidateRun = try await engine.transcribe(
                        utterance, language: alternate, priorContext: alternatePrompt,
                        useFullEncoderContext: true)
                    let candidate = Self.strippingPromptEcho(candidateRun.segments,
                                                             prompt: alternatePrompt)
                    elapsed += candidateRun.inferenceSeconds
                    let candidateText = candidate.map(\.text).joined(separator: " ")
                    let candidateScore = lexicon.score(candidateText)
                    trace += String(format: "; %@ scored %dU/%dH (strength %.2f)",
                                    alternate.badgeLabel, candidateScore.urduMarkers,
                                    candidateScore.hindiMarkers, candidateScore.strength)
                    if candidateScore.indicatedLanguage == alternate,
                       candidateScore.strength >= Self.registerEvidenceThreshold {
                        chosen = alternate
                        chosenSegments = candidate
                        resolved = true
                    }
                } else if !wasAmbiguous {
                    trace += "; register already settled upstream"
                } else {
                    trace += String(format: "; too short (%.2fs) for a confirmatory decode",
                                    utterance.duration)
                }
                trace += resolved ? " -> \(chosen.badgeLabel)"
                                  : " -> kept \(chosen.badgeLabel), still ambiguous"

                guard let self, !Task.isCancelled else { return }
                self.note(trace)
                self.applyWhisperResult(chosenSegments,
                                        replacing: replacedIDs,
                                        romanized: language == .english ? nil : romanized,
                                        language: chosen,
                                        elapsed: elapsed,
                                        registerResolved: resolved)
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                await MainActor.run {
                    self.log.error("whisper failed for \(id): \(error.localizedDescription)")
                }
            }
        }
    }

    /// Lexicon strength a register call needs before it counts as settled.
    private static let registerEvidenceThreshold = 0.34
    /// Below this, an utterance is too short to contain a marker word either
    /// way, so the confirmatory decode would only spend a second to learn
    /// nothing.
    private static let confirmatoryDecodeMinimumDuration: TimeInterval = 1.2

    private func finishWhisperJob(_ id: UUID) {
        whisperTasks[id] = nil
        metrics.pendingWhisperJobs = max(0, metrics.pendingWhisperJobs - 1)
    }

    /// Removes whisper's occasional verbatim echo of the script anchor.
    ///
    /// With short or acoustically ambiguous audio whisper sometimes emits part
    /// of `initial_prompt` as though it had heard it — observed once as
    /// "…اس پردو گفتگو ہے" against an anchor of "یہ ایک اردو گفتگو ہے۔".
    /// The anchor is a fixed string this app chose, so recognising it in the
    /// output is unambiguous rather than a guess about content.
    public nonisolated static func strippingPromptEcho(_ segments: [TranscriptSegment],
                                    prompt: String?) -> [TranscriptSegment] {
        guard let prompt, !prompt.isEmpty else { return segments }
        let anchorWords = prompt
            .split(whereSeparator: { $0.isWhitespace || $0 == "\u{06D4}" || $0 == "\u{0964}" })
            .map(String.init)
            .filter { $0.count > 1 }
        guard anchorWords.count >= 3 else { return segments }
        // Only the full tail of the anchor counts as an echo; individual words
        // like "ہے" are ordinary vocabulary and must not be removed.
        let tail = anchorWords.suffix(3).joined(separator: " ")

        return segments.compactMap { segment in
            guard segment.text.contains(tail) else { return segment }
            var copy = segment
            copy.text = segment.text
                .replacingOccurrences(of: tail, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return copy.text.isEmpty ? nil : copy
        }
    }

    /// Replaces a batch's romanized placeholders with whisper's native-script
    /// segments, keeping the romanized text for inspection.
    private func applyWhisperResult(_ replacements: [TranscriptSegment],
                                    replacing ids: [UUID],
                                    romanized: String?,
                                    language: TranscriptLanguage,
                                    elapsed: Double,
                                    registerResolved: Bool = false) {
        metrics.whisperInferences += 1
        metrics.whisperLastSeconds = elapsed
        metrics.whisperTotalSeconds += elapsed

        let existing = ids.compactMap { id in segments.firstIndex(where: { $0.id == id }) }
        guard let firstIndex = existing.min() else { return }
        // A user who has pinned any of these segments' language by hand has
        // overruled the router, so leaving their choice alone matters more
        // than applying a correction they did not ask for.
        guard !existing.contains(where: { segments[$0].isLanguageOverridden }) else { return }

        // Drop empties, and drop a sub-segment repeating one already emitted
        // in this batch. Whisper occasionally loops near the end of its
        // window and re-emits an earlier sentence verbatim; because these are
        // sub-segments of one utterance, a genuine verbatim repeat within a
        // few seconds is far less likely than the artefact.
        var seen = Set<String>()
        let usable = replacements.compactMap { replacement -> TranscriptSegment? in
            let text = replacement.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let key = text.lowercased()
            guard text.count < 12 || seen.insert(key).inserted else {
                log.debug("dropped a repeated whisper sub-segment: \(text, privacy: .public)")
                return nil
            }
            return replacement
        }
        guard !usable.isEmpty else { return }

        let template = segments[firstIndex]
        let joinedText = usable.map(\.text).joined(separator: " ")

        // Whisper answering in Latin when it was told to write Urdu or Hindi
        // means the audio was not Hindustani: forced to `ur`, it renders
        // genuine Urdu in Nastaliq without exception, so Latin output is a
        // statement about the input. That makes it a usable mis-route signal —
        // the router had put an English phrase on the whisper path — so the
        // language tag is corrected rather than left contradicting its own
        // text.
        if language.isHindustani, TextScript.classify(joinedText) == .latin {
            note(String(format: "mis-route %.2f-%.2fs: whisper answered in Latin for %@, re-tagging as English",
                        template.startMediaTime, template.endMediaTime, language.badgeLabel))
            for index in existing {
                segments[index].localeIdentifier = TranscriptLanguage.english.localeIdentifier
                segments[index].isLanguageAmbiguous = false
            }
            return
        }

        let confidence = usable.compactMap(\.confidence).average ?? template.confidence
        let corrected: [TranscriptSegment] = usable.enumerated().map { index, replacement in
            TranscriptSegment(
                // The first replacement keeps the batch's leading identity so
                // a UI selection or an in-flight override still resolves.
                id: index == 0 ? template.id : replacement.id,
                text: replacement.text,
                startMediaTime: replacement.startMediaTime,
                endMediaTime: replacement.endMediaTime,
                localeIdentifier: language.localeIdentifier,
                confidence: replacement.confidence ?? confidence,
                languageConfidence: registerResolved
                    ? max(template.languageConfidence ?? 0, 0.75)
                    : template.languageConfidence,
                isLanguageAmbiguous: registerResolved ? false : template.isLanguageAmbiguous,
                isLanguageOverridden: false,
                source: template.source,
                isFinal: true,
                engineIdentifier: replacement.engineIdentifier,
                // Attached to the first segment only: repeating the whole
                // batch's romanized text on each piece would misrepresent
                // which words it corresponds to.
                romanizedText: index == 0 ? romanized : nil)
        }

        let removing = Set(ids)
        segments.removeAll { removing.contains($0.id) }
        for segment in corrected { insert(segment) }

        if registerResolved {
            router.setCommittedRegister(language)
            committedLanguage = router.committedLanguage
        }

        if language.isHindustani, TextScript.classify(joinedText) == language.script {
            appendContext(joinedText, language: language)
        }
    }

    private func insert(_ segment: TranscriptSegment) {
        if let index = segments.firstIndex(where: { $0.id == segment.id }) {
            segments[index] = segment
            return
        }
        // Results generally arrive in order, so scanning from the end is the
        // common case being optimised for.
        let index = segments.lastIndex(where: { $0.startMediaTime <= segment.startMediaTime })
            .map { $0 + 1 } ?? 0
        segments.insert(segment, at: index)
    }

    // MARK: Manual override

    /// Pins the language for everything from here on. Always available, never
    /// required.
    public func pinLanguage(_ language: TranscriptLanguage?) {
        router.pin(language)
        committedLanguage = router.committedLanguage
        statusMessage = language.map { "Language pinned to \($0.displayName)." }
    }

    public var pinnedLanguage: TranscriptLanguage? { router.pinned }

    // MARK: GPU lifecycle

    /// Frees the whisper context, and with it the `MTLDevice`, the compiled
    /// pipelines and the 574 MB of mapped weights behind them.
    ///
    /// Called when the app leaves the foreground on iOS, where this is not an
    /// optimisation. iOS refuses Metal command submission from a backgrounded
    /// app, so a resident context is not merely idle — the next inference
    /// through it would fail. It is also by a wide margin the largest single
    /// allocation the app makes, which is exactly what jetsam looks at when it
    /// decides who to kill while a recording is still running.
    ///
    /// Any inference in flight is cancelled rather than waited for: it cannot
    /// complete, because the GPU it needs has just been taken away.
    public func releaseGPUResources() async {
        isGPUPermitted = false
        whisperLoadTask?.cancel()
        whisperLoadTask = nil
        for task in whisperTasks.values { task.cancel() }
        whisperTasks = [:]
        metrics.pendingWhisperJobs = 0
        pendingBatch = nil
        guard let engine = whisperEngine else { return }
        whisperEngine = nil
        await engine.teardown()
        log.info("released the whisper context for backgrounding")
    }

    /// Marks the GPU usable again. Does *not* reload the model: whisper is
    /// only needed when there is something to transcribe, and the two paths
    /// that need it — a live recording and a post-recording pass — both load
    /// it themselves. Reloading here would spend several seconds and 574 MB
    /// every time the user glanced at the app.
    public func allowGPU() {
        isGPUPermitted = true
    }

    /// Whether a whisper context may be created with Metal enabled.
    ///
    /// Read by the two places that build one. Starts true so the macOS build,
    /// which never clears it, behaves exactly as it did.
    private var isGPUPermitted = true

    /// Releases every `AssetInventory` locale reservation.
    ///
    /// Exposed so a termination handler can call it. Reservations are capped
    /// at five per machine and they leak across processes — one was found
    /// still held at startup from an earlier run — so every exit path has to
    /// clear them, not just the tidy one.
    public func releaseAllReservations() async {
        if #available(macOS 26, iOS 26, *) {
            await LocaleReservationManager.shared.releaseAll()
        }
    }

    /// What the system currently reports as reserved. Verification asserts
    /// this is empty after teardown.
    public func systemReservedLocaleIdentifiers() async -> [String] {
        if #available(macOS 26, iOS 26, *) {
            return await LocaleReservationManager.shared.systemReservedLocales.map(\.identifier)
        }
        return []
    }

    /// Re-transcribes one segment in a language the user chose.
    ///
    /// The point of the ambiguity flag is that the user can see when Scribe
    /// guessed, and this is what lets them act on it. Re-running whisper with
    /// the other register is cheap, roughly a second.
    public func overrideLanguage(_ language: TranscriptLanguage,
                                 for segmentID: UUID) async {
        guard let index = segments.firstIndex(where: { $0.id == segmentID }) else { return }
        var segment = segments[index]
        segment.isLanguageOverridden = true
        segment.localeIdentifier = language.localeIdentifier
        segment.isLanguageAmbiguous = false
        segment.languageConfidence = 1
        segments[index] = segment

        guard language.isHindustani, let engine = whisperEngine else { return }
        guard let slice = history.slice(from: segment.startMediaTime, to: segment.endMediaTime) else {
            statusMessage = "That audio is no longer in memory, so it cannot be re-transcribed live. "
                          + "Re-transcribe the saved session instead."
            return
        }
        let utterance = Utterance(samples: slice.samples,
                                  startMediaTime: slice.startMediaTime,
                                  source: segment.source)
        do {
            let prompt = whisperPrompt(for: language, utteranceDuration: utterance.duration)
            let run = try await engine.transcribe(utterance, language: language,
                                                  priorContext: prompt)
            let replacements = Self.strippingPromptEcho(run.segments, prompt: prompt)
            let joined = replacements.map(\.text).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !joined.isEmpty,
                  let current = segments.firstIndex(where: { $0.id == segmentID }) else { return }
            var updated = segments[current]
            if updated.romanizedText == nil { updated.romanizedText = updated.text }
            updated.text = joined
            updated.engineIdentifier = replacements.first?.engineIdentifier
            segments[current] = updated
            metrics.whisperInferences += 1
            metrics.whisperLastSeconds = run.inferenceSeconds
            metrics.whisperTotalSeconds += run.inferenceSeconds
        } catch {
            statusMessage = "Could not re-transcribe that segment: \(error.localizedDescription)"
        }
    }

    // MARK: Finishing

    /// Where the time between "stop" and "the transcript is final" goes.
    ///
    /// Named phases with measured durations, because this was two minutes of
    /// apparently frozen app and every explanation for it was a guess. Published
    /// so the UI can say which phase is running, and logged so the answer
    /// survives the process.
    public enum FinishPhase: String, Sendable {
        case drainingAudio = "draining the last audio"
        case applyingVotes = "applying language-ID votes"
        case finalisingRecogniser = "finalising the recogniser"
        case nativeScript = "converting to native script"
        case releasingEngines = "releasing the engines"
        case done = "done"
    }

    /// The phase `finish()` is currently in, or `nil` when it is not running.
    public private(set) var finishPhase: FinishPhase?
    /// Outstanding native-script corrections, so the UI can count down rather
    /// than show an indeterminate spinner.
    public private(set) var finishPendingCorrections = 0

    /// Flushes both engines and returns the finished transcript.
    public func finish() async -> [TranscriptSegment] {
        guard state == .running || state == .preparing else { return segments }
        state = .finishing
        feed?.setEnabled(false)

        let startedAt = Date()
        var phaseStart = startedAt
        var timings: [(FinishPhase, Double)] = []
        func enter(_ phase: FinishPhase) {
            let now = Date()
            if let previous = finishPhase, previous != .done {
                timings.append((previous, now.timeIntervalSince(phaseStart)))
            }
            phaseStart = now
            finishPhase = phase
        }
        enter(.drainingAudio)

        drainTask?.cancel()
        drainTask = nil
        // One last language-ID pump before the drain that consumes the tail, so
        // the closing seconds of a recording are routed on the same evidence as
        // the rest of it.
        pumpLanguageID()
        // Drain whatever the 100 ms loop had not picked up yet, so the last
        // words of a meeting are not lost to a timing accident.
        if let chunk = feed?.drainRemainder() {
            history.append(chunk.samples, startMediaTime: chunk.startMediaTime)
            if let engine = appleEngine, #available(macOS 26, iOS 26, *) {
                let format = await (engine as? AppleSpeechEngine)?.negotiatedFormat
                    ?? TranscriptionAudioFormat.int16Mono
                await Self.feed(chunk, to: engine, format: format)
            }
        }

        // Every outstanding vote has to be applied *before* the transcriber is
        // finalised, because finalising is what flushes its last results and
        // those results are tagged from the vote history. Draining afterwards
        // would leave the closing phrases of a recording tagged from an
        // incomplete picture — the one place where the whole point of
        // timestamped evidence would be quietly lost.
        enter(.applyingVotes)
        pumpLanguageID()
        await drainLanguageIDQueue()

        enter(.finalisingRecogniser)
        if let engine = appleEngine {
            try? await engine.finalize()
        }
        _ = await appleResultsTask?.value
        appleResultsTask = nil

        // The last Hindustani run has no following phrase to close it, so
        // without this the final utterance of a meeting would be saved
        // romanized.
        enter(.nativeScript)
        if settings.transcriptionEngine == .whisperOnly {
            // A recording shorter than the time it takes to load the model still gets
            // Whisper's words.
            await whisperLoadTask?.value
            followTask?.cancel()
            await followTask?.value
            statusMessage = "Whisper is writing the last words…"
            await followOnce(toTheEnd: true)
        }
        flushWhisperBatch(engine: whisperEngine)

        // Every outstanding whisper correction has to land before the
        // transcript is saved, or a session would be persisted with romanized
        // text that the app had already computed the Nastaliq for.
        let outstanding = Array(whisperTasks.values)
        finishPendingCorrections = outstanding.count
        if !outstanding.isEmpty {
            statusMessage = "Finishing \(outstanding.count) native-script correction(s)…"
        }
        for task in outstanding {
            _ = await task.value
            finishPendingCorrections = max(0, finishPendingCorrections - 1)
            if finishPendingCorrections > 0 {
                statusMessage = "Finishing \(finishPendingCorrections) native-script correction(s)…"
            }
        }
        finishPendingCorrections = 0

        volatileSegment = nil
        statusMessage = nil
        enter(.releasingEngines)
        await teardown()
        enter(.done)
        finishPhase = nil
        state = .idle

        // The whole point of the phase breakdown: two minutes of apparently
        // frozen app used to leave nothing behind to explain itself.
        let total = Date().timeIntervalSince(startedAt)
        let breakdown = timings
            .map { String(format: "%@ %.1fs", $0.0.rawValue, $0.1) }
            .joined(separator: ", ")
        log.notice("""
            finish took \(String(format: "%.1f", total), privacy: .public)s \
            for \(self.segments.count, privacy: .public) segments — \(breakdown, privacy: .public)
            """)
        note(String(format: "finish %.1fs: %@", total, breakdown))
        return segments
    }

    public func cancel() async {
        drainTask?.cancel()
        appleResultsTask?.cancel()
        languageIDConsumer?.cancel()
        for task in whisperTasks.values { task.cancel() }
        whisperTasks = [:]
        await teardown()
        state = .idle
    }

    private func teardown() async {
        followTask?.cancel()
        followTask = nil
        whisperReadUpTo = 0
        whisperLoadTask?.cancel()
        whisperLoadTask = nil
        capturedFeed.withLockUnchecked { $0 = nil }
        feed = nil
        await drainLanguageIDQueue()
        // An in-flight model download is deliberately left running: it is for the
        // next recording, not this one, and cancelling it would throw away the
        // progress that makes the next one faster. The store deduplicates by URL,
        // so clearing the handle cannot start a second copy.
        languageIDLoadTask = nil
        if let languageID { await languageID.teardown() }
        languageID = nil
        isLanguageIDActive = false
        recentVotes = []
        lastVoteOnset = nil
        if let engine = appleEngine { await engine.teardown() }
        appleEngine = nil
        if let whisperEngine { await whisperEngine.teardown() }
        whisperEngine = nil
        mediaTimeOrigin = nil
        pendingSwitchStart = nil
        // Belt and braces on the thing most likely to leak across processes.
        if #available(macOS 26, iOS 26, *) {
            await LocaleReservationManager.shared.releaseAll()
        }
    }

    // MARK: Re-transcribing a saved session

    /// Transcribes a recording that already exists on disk.
    ///
    /// The same routing runs over file audio as over live audio, so an old
    /// session can be re-transcribed, or transcribed again with a different
    /// model, and get the same treatment. This is also the path that recovers
    /// a session recorded before transcription existed at all.
    public func transcribeSession(_ session: Session,
                                 store: SessionStore,
                                 preferredSource: AudioSource = .microphone) async -> [TranscriptSegment] {
        guard state == .idle else {
            lastError = "Transcription is busy (\(state.rawValue)). Wait for it to finish, then try again."
            log.error("""
                re-transcribe refused for \(session.id.uuidString, privacy: .public): \
                state is \(self.state.rawValue, privacy: .public), not idle
                """)
            return []
        }
        guard #available(macOS 26, iOS 26, *) else {
            lastError = "Transcription needs macOS 26 or later."
            return []
        }
        state = .preparing
        lastError = nil
        segments = []
        volatileSegment = nil
        metrics = Metrics()
        history.reset()
        beginReprocessing(session: session.id)

        let track = session.tracks.first { $0.source == preferredSource }
            ?? session.primaryTrack
        guard let track else {
            state = .idle
            endReprocessing()
            lastError = "That session has no audio track to transcribe."
            log.error("""
                re-transcribe refused for \(session.id.uuidString, privacy: .public): \
                no track for \(preferredSource.rawValue, privacy: .public) and no primary track
                """)
            return []
        }
        log.notice("""
            re-transcribe \(session.id.uuidString, privacy: .public) from \
            \(track.source.rawValue, privacy: .public) \
            (\(String(format: "%.1f", track.duration), privacy: .public)s on the label)
            """)
        state = .idle
        earlier = session.transcript
        return await transcribeAudioFile(store.url(for: track, in: session),
                                         source: track.source,
                                         sessionID: session.id)
    }

    /// Transcribes the microphone and system-audio tracks as two separate
    /// passes, so the result can be split into "you" and "everyone else".
    ///
    /// This is the only way to get speaker attribution out of a recording, and
    /// it is offered rather than made the default because it is strictly worse
    /// on every other axis, and the costs are worth stating plainly:
    ///
    /// * **It runs the whole recogniser twice.** Two full passes over an hour
    ///   of audio instead of one, and whisper's share of that is roughly a
    ///   second per utterance. On this machine a 7-minute meeting took about
    ///   40 s the ordinary way; this takes about twice that.
    /// * **It reads two files instead of one.** On a library synced to iCloud
    ///   where the audio is evicted, that is two downloads rather than one.
    /// * **Each side is transcribed without the other for context.** Nothing is
    ///   lost — both sides are still in the output — but a recogniser resolving
    ///   an ambiguous word has less to go on than it does on the mix.
    ///
    /// What it buys is the one thing the mix structurally cannot provide, and
    /// the reason the trade is offered at all: a commitment the user made and a
    /// commitment they merely heard stop being the same sentence.
    ///
    /// Deliberately sequential. Both passes want the same locale reservation
    /// and the same whisper context, and running them concurrently would either
    /// deadlock on the reservation or double the peak memory for no wall-clock
    /// gain, since inference is already saturating the machine.
    public func transcribeSessionSeparatingSpeakers(
        _ session: Session,
        store: SessionStore
    ) async -> [TranscriptSegment] {
        let sides: [AudioSource] = [.microphone, .systemAudio]
        let tracks = sides.compactMap { side in
            session.tracks.first { $0.source == side }
        }
        guard tracks.count == 2 else {
            lastError = "“\(session.title)” does not have separate microphone and "
                + "system-audio files, so its two sides cannot be transcribed apart. "
                + "Only recordings made with both capture paths switched on can be."
            log.error("""
                separate-speaker transcribe refused for \
                \(session.id.uuidString, privacy: .public): \
                \(tracks.count, privacy: .public) of 2 tracks present
                """)
            return []
        }

        var merged: [TranscriptSegment] = []
        var silentSides: [AudioSource] = []
        for track in tracks {
            let side = await transcribeAudioFile(store.url(for: track, in: session),
                                                 source: track.source,
                                                 sessionID: session.id)
            merged.append(contentsOf: side)
            if side.isEmpty { silentSides.append(track.source) }
            log.notice("""
                separate-speaker pass over \(track.source.rawValue, privacy: .public) \
                produced \(side.count, privacy: .public) segment(s)
                """)
        }

        // A side with nothing in it is an ordinary outcome, not a failure: a
        // call the user never unmuted in has a silent microphone track, and a
        // recording made without anyone else on it has a silent system-audio
        // track. `transcribeAudioFile` cannot know that — from where it stands
        // an empty decode is exactly the failure it exists to stop reporting as
        // success — so it sets `lastError`, and leaving that set would put a red
        // banner over a pass that did what was asked. Cleared here, where both
        // sides are in view and the emptiness can be read for what it is.
        //
        // Only when something came back. If both sides were silent the error is
        // the truth and stays.
        if !merged.isEmpty, !silentSides.isEmpty {
            lastError = nil
            log.notice("""
                separate-speaker pass: \
                \(silentSides.map(\.rawValue).joined(separator: ", "), privacy: .public) \
                had no speech, which is not an error
                """)
        }

        // Interleaved by media time, because both tracks share the recording's
        // clock and the reader wants the conversation in the order it happened
        // rather than one side after the other. Ties keep the microphone first:
        // `sorted(by:)` is not stable, and two exports of one transcript that
        // differ in line order would look like the transcript had changed.
        merged = merged.enumerated()
            .sorted { ($0.element.startMediaTime, $0.offset) < ($1.element.startMediaTime, $1.offset) }
            .map(\.element)
        segments = merged
        return merged
    }

    private func beginReprocessing(session id: UUID?) {
        reprocessingProgress = 0
        reprocessingSessionID = id
    }

    private func endReprocessing() {
        reprocessingProgress = nil
        reprocessingSessionID = nil
    }

    /// Transcribes any audio file through the full live pipeline.
    ///
    /// Shared by session re-transcription and by the headless probe, so the
    /// thing being tested off-line is the same code that runs in a meeting
    /// rather than a reimplementation of it.
    public func transcribeAudioFile(_ url: URL,
                                    source fileSource: AudioSource = .microphone,
                                    sessionID: UUID? = nil) async -> [TranscriptSegment] {
        guard state == .idle else {
            lastError = "Transcription is busy (\(state.rawValue)). Wait for it to finish, then try again."
            log.error("""
                transcribeAudioFile refused \(url.lastPathComponent, privacy: .public): \
                state is \(self.state.rawValue, privacy: .public), not idle
                """)
            return []
        }
        guard #available(macOS 26, iOS 26, *) else {
            lastError = "Transcription needs macOS 26 or later."
            return []
        }
        let startedAt = Date()
        state = .preparing
        lastError = nil
        segments = []
        volatileSegment = nil
        metrics = Metrics()
        recentContext = [:]
        history.reset()
        beginReprocessing(session: sessionID)

        await prepareLanguageID()
        resetRouter()
        source = fileSource

        let samples: [Float]
        do {
            samples = try await Self.loadSamplesOffMainActor(from: url)
        } catch {
            state = .idle
            endReprocessing()
            lastError = "Could not read the audio for this recording: \(error.localizedDescription)"
            log.error("""
                could not read \(url.path, privacy: .public): \
                \(error.localizedDescription, privacy: .public)
                """)
            return []
        }
        let audioSeconds = Double(samples.count) / TranscriptionAudioFormat.sampleRate
        log.notice("""
            loaded \(samples.count, privacy: .public) samples \
            (\(String(format: "%.1f", audioSeconds), privacy: .public)s) from \
            \(url.lastPathComponent, privacy: .public) in \
            \(String(format: "%.1f", Date().timeIntervalSince(startedAt)), privacy: .public)s
            """)
        // An empty or near-empty decode is the failure that used to be
        // indistinguishable from success: the loop below would not run, the
        // recogniser would be handed nothing, and an empty transcript would come
        // back with no error attached. A file too short to hold a word is not
        // something to transcribe silently.
        guard audioSeconds >= 0.5 else {
            state = .idle
            endReprocessing()
            lastError = samples.isEmpty
                ? "That recording's audio file decoded to no audio at all, so there is nothing to transcribe."
                : String(format: "That recording's audio file decoded to only %.2f seconds of audio, "
                         + "which is too short to transcribe.", audioSeconds)
            log.error("""
                refusing to transcribe \(url.lastPathComponent, privacy: .public): \
                decoded only \(samples.count, privacy: .public) samples
                """)
            return []
        }
        if readsSavedWithWhisperAlone, settings.transcriptionEngine == .whisperOnly, let lines = await readWithWhisper(samples, source: fileSource) {
            endReprocessing()
            state = .idle
            segments = lines
            return lines
        }
        let apple = AppleSpeechEngine(locale: Locale(identifier: "en_US"),
                                      source: fileSource,
                                      contextualStrings: englishVocabulary)
        do {
            try await apple.prepare(languages: [Locale(identifier: "en_US")])
        } catch {
            state = .idle
            endReprocessing()
            lastError = "The recogniser could not start: "
                      + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            log.error("""
                recogniser failed to start for \(url.lastPathComponent, privacy: .public): \
                \(error.localizedDescription, privacy: .public)
                """)
            return []
        }
        appleEngine = apple

        if settings.transcriptionEngine.usesWhisper, let model = await modelStore.resolvedModel(preferring: settings.whisperModelID),
           let modelURL = await modelStore.installedURL(for: model) {
            let whisper = WhisperEngine(model: model, modelURL: modelURL, source: fileSource)
            if (try? await whisper.prepare(languages: [])) != nil { whisperEngine = whisper }
        }
        if whisperEngine == nil {
            log.notice("no whisper model loaded; Hindustani will come back romanized")
        }

        state = .running
        startAppleResultLoop(apple)

        // The whole file goes into history up front: it is bounded by the
        // window, and re-transcription is not latency-sensitive, so paying
        // memory for simplicity is the right trade here.
        let format = await apple.negotiatedFormat ?? TranscriptionAudioFormat.int16Mono
        let chunkSamples = Int(TranscriptionAudioFormat.sampleRate * 0.5)
        var offset = 0
        while offset < samples.count {
            let end = min(offset + chunkSamples, samples.count)
            let chunk = Array(samples[offset..<end])
            let startMediaTime = Double(offset) / TranscriptionAudioFormat.sampleRate
            history.append(chunk, startMediaTime: startMediaTime)
            // Awaited inline here rather than queued as it is live. This path is
            // not latency-sensitive, and running in lockstep with the audio makes
            // the ordering of votes against results deterministic — which is what
            // makes the headless probe a usable place to debug routing.
            if let identifier = languageID {
                for window in windower.append(chunk, startMediaTime: startMediaTime) {
                    await identifyAndApply(window, using: identifier)
                }
            }
            if let buffer = AudioBufferBridge.int16Buffer(from: chunk, format: format) {
                await apple.consume(buffer, at: CMTime(seconds: startMediaTime,
                                                       preferredTimescale: 16_000))
            }
            offset = end
            if settings.transcriptionEngine == .whisperOnly { await followOnce() }
            reprocessingProgress = Double(offset) / Double(samples.count)
            // Yield so the result collector and the UI both get a turn; without
            // this the whole file is pushed in before a single result is read.
            await Task.yield()
        }

        let finished = await finish()
        endReprocessing()
        let elapsed = Date().timeIntervalSince(startedAt)
        // Zero segments out of real audio is a result, not an absence of one,
        // and it has to be said out loud. Silence here is what made a failed
        // re-transcription look exactly like a successful one.
        if finished.isEmpty {
            lastError = String(format: "The recogniser produced no text from %.0f seconds of audio. "
                               + "The recording may be silent, or its speech assets may be missing.",
                               audioSeconds)
        }
        log.notice("""
            transcribed \(url.lastPathComponent, privacy: .public): \
            \(finished.count, privacy: .public) segment(s) from \
            \(String(format: "%.1f", audioSeconds), privacy: .public)s of audio \
            in \(String(format: "%.1f", elapsed), privacy: .public)s
            """)
        return finished
    }

    /// `nil` when Whisper cannot be used or finds nothing, and then the ordinary way is
    /// tried, so that a missing model never means no transcript.
    private func readWithWhisper(_ samples: [Float], source: AudioSource) async -> [TranscriptSegment]? {
        guard let model = await modelStore.resolvedModel(preferring: settings.whisperModelID), let url = await modelStore.installedURL(for: model) else { return nil }
        let engine = WhisperEngine(model: model, modelURL: url, source: source), startedAt = Date()
        guard (try? await engine.prepare(languages: [])) != nil else { return nil }
        whisperEngine = engine
        state = .running
        let reader = WhisperReader(engine: engine, detector: languageID, vocabulary: settings.vocabulary, script: settings.scriptPreference, source: source, pinned: pinnedLanguage, witness: Self.witness(earlier))
        earlier = []
        let lines = try? await reader.read(samples) { fraction in
            Task { @MainActor [weak self] in if self?.reprocessingProgress != nil { self?.reprocessingProgress = fraction } }
        }
        metrics.whisperInferences = await engine.inferenceCount
        metrics.whisperTotalSeconds = await engine.totalInferenceSeconds
        await teardown()
        log.notice("""
            whisper read \(String(format: "%.0f", Double(samples.count) / TranscriptionAudioFormat.sampleRate), privacy: .public)s as \(lines?.count ?? 0, privacy: .public) lines \
            in \(String(format: "%.1f", Date().timeIntervalSince(startedAt)), privacy: .public)s
            """)
        return lines?.isEmpty == false ? lines : nil
    }

    /// The transcript that is being replaced, for what Apple's recogniser had heard.
    public var earlier: [TranscriptSegment] = []

    private static func witness(_ segments: [TranscriptSegment]) -> @Sendable (ClosedRange<TimeInterval>) -> String {
        let heard = segments.compactMap { segment -> (start: TimeInterval, end: TimeInterval, text: String)? in
            let text = segment.engineIdentifier?.hasPrefix("apple") == true ? segment.text : segment.romanizedText
            return text.map { (segment.startMediaTime, segment.endMediaTime, $0) }
        }
        return { range in heard.filter { $0.start < range.upperBound && $0.end > range.lowerBound }.map(\.text).joined(separator: " ") }
    }

    /// Off only to compare the two ways of doing it.
    public var readsSavedWithWhisperAlone = true

    /// Decodes a file to 16 kHz mono off the main actor.
    ///
    /// `loadMonoSamples` is synchronous, and this type is `@MainActor`, so
    /// calling it directly blocked the main thread for the whole decode. That
    /// is usually milliseconds and was invisible — until a recording folder
    /// that reads at a few hundred KB/s turned it into half a minute of frozen,
    /// unexplained window before anything else in this method could run.
    private nonisolated static func loadSamplesOffMainActor(from url: URL) async throws -> [Float] {
        try await Task.detached(priority: .userInitiated) {
            try AudioBufferBridge.loadMonoSamples(from: url)
        }.value
    }
}

extension Collection where Element == Double {
    /// `nil` rather than zero for an empty collection: a mean of no
    /// measurements is not a measurement of zero.
    var average: Double? {
        isEmpty ? nil : reduce(0, +) / Double(count)
    }
}
