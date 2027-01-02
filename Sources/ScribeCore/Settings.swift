import Foundation
import Observation

/// Shipping defaults, several of which differ between the Mac and the phone.
///
/// Gathered here rather than spelled out at each property so the platform
/// differences can be read as one set. None of them is taste: each follows
/// from the phone being a battery-powered device with a locked screen, a much
/// smaller disk, and a sandbox that forbids recording other apps.
public enum SettingsDefaults {
    #if os(macOS)
    public static let systemAudioEnabled = true
    /// Five minutes bounds crash damage while keeping the number of files per
    /// meeting sane.
    public static let segmentDuration: TimeInterval = 300
    /// Run until told to stop. A Mac on mains power can.
    public static let autoStopAfter: TimeInterval? = nil
    public static let liveTranscriptionEnabled = true
    public static let transcriptionEngine = TranscriptionEngineChoice.whisperOnly
    public static let whisperModelID = "large-v3-turbo-q8_0"
    public static let diskWarningBytes: Int64 = 2 * 1_000_000_000
    public static let diskCriticalBytes: Int64 = 500 * 1_000_000
    #else
    /// No iOS app can record another app's audio, so there is nothing for this
    /// to turn on. It stays in the model because the recording engine and the
    /// snapshot are shared, but the iOS interface does not offer it — a
    /// permanently disabled switch would imply a grant the user could give.
    public static let systemAudioEnabled = false
    public static let transcriptionEngine = TranscriptionEngineChoice.dualRouted
    public static let whisperModelID = "large-v3-turbo-q5_0"
    /// Two minutes rather than five. The phone's failure mode is not a crash,
    /// it is jetsam killing a backgrounded app, and it gets no warning and no
    /// chance to finalise the container — so the unfinalised tail has to be
    /// smaller.
    public static let segmentDuration: TimeInterval = 120
    /// Two hours, rather than indefinitely. An unattended recorder left
    /// running on a phone flattens the battery and fills the disk, and neither
    /// is recoverable in the way it is on a Mac.
    public static let autoStopAfter: TimeInterval? = 2 * 60 * 60
    /// Off, and this is a platform limit rather than a preference. iOS refuses
    /// Metal work to a backgrounded app, so a live whisper pass cannot survive
    /// the screen locking — which is the normal state of a phone on a table
    /// during a meeting. Whisper runs as a post-recording foreground pass
    /// instead, where it is allowed the GPU.
    public static let liveTranscriptionEnabled = false
    /// Tighter than the Mac's, because a phone has an order of magnitude less
    /// free space and no way to plug in more.
    public static let diskWarningBytes: Int64 = 1_000_000_000
    public static let diskCriticalBytes: Int64 = 250 * 1_000_000
    #endif
}

/// User-visible settings, persisted to `UserDefaults`.
@MainActor
@Observable
public final class Settings {
    public static let shared = Settings()

    private let defaults: UserDefaults
    private var isLoading = false

    // MARK: Audio

    public var micEnabled: Bool = true { didSet { persist() } }
    public var systemAudioEnabled: Bool = SettingsDefaults.systemAudioEnabled { didSet { persist() } }
    /// Linear gain, 0...2. Applied before summing.
    public var micGain: Float = 1.0 { didSet { persist() } }
    public var systemAudioGain: Float = 1.0 { didSet { persist() } }
    /// `nil` means follow the system default input device.
    public var preferredMicDeviceUID: String? = nil { didSet { persist() } }

    // MARK: Recording

    /// Rolling segment length. See `SettingsDefaults` for why the phone rolls
    /// its segments more often than the Mac does.
    public var segmentDuration: TimeInterval = SettingsDefaults.segmentDuration { didSet { persist() } }
    /// AAC bit rate per source. 64 kbps is ~29 MB/hour; WAV would be ~345.
    public var bitRatePerSource: Int = 64_000 { didSet { persist() } }
    /// Auto-stop after this many seconds. `nil` runs indefinitely.
    public var autoStopAfter: TimeInterval? = SettingsDefaults.autoStopAfter { didSet { persist() } }
    /// Keep the individual segment files after a successful concatenation.
    public var keepSegmentsAfterConcat: Bool = false { didSet { persist() } }

    // MARK: Always Listening

    /// Whether the mode is armed.
    ///
    /// Persisted because the user asked for it to run "until I turn it off",
    /// and quitting the app is not turning it off. Restored on launch, loudly
    /// rather than quietly: an always-on microphone that comes back by itself
    /// without saying so is a nasty surprise.
    public var alwaysListeningEnabled: Bool = false { didSet { persist() } }

    /// Days to keep recordings this mode made. Zero keeps them indefinitely.
    ///
    /// Ten days is long enough that a conversation is still there when somebody
    /// remembers it happened last week, and short enough that the mode has a
    /// bounded footprint on a disk that does not have room for an unbounded
    /// one.
    ///
    /// It was fourteen while this mode captured the microphone alone. Capturing
    /// the machine's audio as well put the measured cost up from 33 MB an hour
    /// of conversation to 46, so the window came down by about the same
    /// proportion: ten days of the wider capture is the same footprint
    /// fourteen days of the narrower one was, and that footprint was the number
    /// chosen against this volume in the first place. Roughly 1.9 GB for
    /// somebody who talks for four hours a day, against a reserve of 5 GB and
    /// 8.9 GB free.
    public var alwaysListeningRetentionDays: Int = 10 { didSet { persist() } }

    /// Silence that ends one conversation and arms the next, in seconds.
    public var alwaysListeningSplitSilence: TimeInterval = 25 { didSet { persist() } }

    /// Free space below which Always Listening will not open a conversation.
    ///
    /// Deliberately far above `diskCriticalBytes`. The disk guard's job is to
    /// stop a recording the user is sitting in front of before the volume
    /// fills; this one's job is to stop an unattended background recorder from
    /// consuming the last few gigabytes while nobody is watching. A recorder
    /// that runs on its own should give up much earlier than one a person
    /// deliberately started.
    public var alwaysListeningReserveBytes: Int64 = 5 * 1_000_000_000 { didSet { persist() } }

    // MARK: Armed Standby

    /// How long armed standby holds the microphone open with nothing recording
    /// before it disarms itself, in seconds.
    ///
    /// Armed standby exists because iOS will not let a backgrounded app switch
    /// the microphone on, so the session has to be opened in the foreground and
    /// held. Holding it costs battery and lights the orange indicator for the
    /// whole time, which is a price worth paying for the hour around a meeting
    /// and not worth paying for the three days somebody forgets about it. An
    /// hour covers the intended use and bounds the mistake.
    ///
    /// A stored zero means never, and it is a real choice rather than a missing
    /// value — see `ArmedStandbyTimeout`, which owns the range and does the
    /// clamping. It is clamped on the way in rather than only on the way off
    /// disk because the phone now lets the user enter a duration of their own,
    /// and a setting that decides how long a microphone stays open should not
    /// depend on every caller having remembered to check it.
    ///
    /// Note there is deliberately no persisted "armed" flag to go with this.
    /// Arming is only legal in the foreground, and a microphone that comes back
    /// by itself across launches is precisely the surprise the Always Listening
    /// note above warns against. The user arms it each time, on purpose.
    ///
    /// The correction re-enters this observer and has to stop, which is why it
    /// is conditional rather than an unguarded assignment: `@Observable`
    /// rewrites the stored property into a computed one, so writing to it from
    /// inside `didSet` runs `didSet` again — unlike a plain stored property,
    /// where it would not. `clamp` is idempotent, so the second pass changes
    /// nothing, finds nothing to correct, and persists.
    public var armedStandbyIdleTimeout: TimeInterval = ArmedStandbyTimeout.default {
        didSet {
            let clamped = ArmedStandbyTimeout.clamp(armedStandbyIdleTimeout)
            guard clamped == armedStandbyIdleTimeout else {
                armedStandbyIdleTimeout = clamped
                return
            }
            persist()
        }
    }

    // MARK: Transcription

    /// Which script to land on when Urdu and Hindi are genuinely
    /// indistinguishable. Defaults to Urdu because that is the user's
    /// register, and because a default is unavoidable — the two are the same
    /// spoken language.
    public var scriptPreference: ScriptPreference = .urduNastaliq { didSet { persist() } }
    /// Transcribe while recording rather than only on demand afterwards.
    /// Off on iOS; see `SettingsDefaults` for why that is not a choice.
    public var liveTranscriptionEnabled: Bool = SettingsDefaults.liveTranscriptionEnabled { didSet { persist() } }
    public var transcriptionEngine: TranscriptionEngineChoice = SettingsDefaults.transcriptionEngine { didSet { persist() } }
    /// `WhisperModel.id` to prefer. Ignored when that model is not downloaded.
    public var whisperModelID: String = SettingsDefaults.whisperModelID { didSet { persist() } }
    /// Which capture path feeds the recogniser.
    ///
    /// The mix, which is a reversal. The microphone track used to be the default,
    /// on the reasoning that the mix carries system audio at whatever gain the
    /// user set and that meeting audio re-entering the microphone from a speaker
    /// makes a recogniser's job harder. Both of those are true and neither is the
    /// first-order problem.
    ///
    /// The first-order problem is that a meeting has two sides, and either
    /// single-source choice silently discards one of them. `microphone` transcribes
    /// only the user; `systemAudio` transcribes only everyone else. A real 7:25
    /// stand-up recorded here had `systemAudio` left set by a verification script,
    /// and the resulting transcript contained not one word the user themselves
    /// said — with nothing in the interface indicating that half the meeting was
    /// missing rather than silent. Given the default capture profile is
    /// `microphoneAndSystemAudio`, transcribing one source contradicts what the
    /// recorder was asked to record.
    ///
    /// The mix is also the track the user plays back, so transcript timestamps
    /// line up with the audio they are actually listening to; against a
    /// single-source transcript the two drift apart wherever the other side was
    /// speaking.
    ///
    /// The cost is real and worth stating: overlapped speech transcribes worse
    /// than clean speech, so some utterances will be poorer than they would have
    /// been on an isolated track. That is a quality trade on some phrases against
    /// structurally losing half the content, which is not a close call. Both
    /// single-source options remain available for a user who wants one side only.
    public var transcriptionSource: AudioSource = .mixed { didSet { persist() } }
    /// Consecutive agreeing utterances required before a language switch is
    /// committed.
    ///
    /// Only consulted when acoustic language ID is unavailable. With it running,
    /// the hysteresis counts 0.15 s windows rather than three-second utterances
    /// and is governed by `LanguageRouter.Configuration`'s acoustic settings —
    /// this knob would mean something quite different there and reusing it would
    /// silently change what the user had asked for.
    public var languageSwitchAgreements: Int = 2 { didSet { persist() } }
    /// `LanguageIDModel.id` to use for acoustic language detection.
    ///
    /// A literal rather than a reference to `LanguageIDModel.tiny` because that
    /// type lives in the transcription target, which depends on this one. An
    /// unrecognised value falls back to whichever language-ID model is installed.
    public var languageIDModelID: String = "lid-tiny" { didSet { persist() } }
    /// Fetch the 74 MB language-detection model on demand.
    ///
    /// Only ever acts when a transcription model is already installed, so it
    /// continues a decision the user has already made about downloading weights
    /// rather than making a new one for them. With it off, or with nothing
    /// installed, language switching falls back to Apple's confidence signal and
    /// the status line says so.
    public var automaticallyFetchLanguageIDModel: Bool = true { didSet { persist() } }

    // MARK: ChatGPT hand-off

    /// Whether the ChatGPT hand-off is offered at all.
    ///
    /// Present because this is the one feature that sends a transcript off the
    /// machine. Everything else Scribe does is local, and a user who wants it
    /// to stay that way is entitled to remove the button rather than to be
    /// trusted not to press it.
    public var chatGPTHandoffEnabled: Bool = true { didSet { persist() } }

    /// Set once the user has read the confirmation explaining that a hand-off
    /// sends the transcript to OpenAI, and asked not to be shown it again.
    ///
    /// Starts false, and nothing is ever sent while it is false: the first
    /// hand-off shows the sheet instead of proceeding. Separate from
    /// `chatGPTHandoffEnabled` so that turning the feature off and on again
    /// does not re-consent on the user's behalf.
    public var chatGPTPrivacyAcknowledged: Bool = false { didSet { persist() } }
    /// Asked separately. Agreeing to one company is not agreeing to another.
    public var claudePrivacyAcknowledged: Bool = false { didSet { persist() } }

    /// Which query parameter the browser fallback uses.
    ///
    /// `q` is the documented one and is what was measured to work here.
    /// `prompt` exists because reports of `q` being ignored are frequent
    /// enough that the user should be able to switch without waiting for a new
    /// build.
    public var chatGPTWebQueryKey: ChatGPTHandoff.WebQueryKey = .q { didSet { persist() } }

    /// Whether finishing a recording should compose the hand-off on its own.
    ///
    /// Off by default, and that is not timidity: the feature's whole job is to
    /// put a transcript in front of OpenAI without being asked each time, which
    /// is precisely the thing a user has to opt into rather than discover.
    ///
    /// Worth being exact about what "automatic" can mean here, because the word
    /// promises more than the free path can deliver. Nothing is ever sent. The
    /// share sheet opens with the prompt and the transcript in it and a human
    /// taps send, because reaching OpenAI without a human in the loop needs an
    /// API key and Scribe has none by design. So this automates the composing
    /// and the opening, and stops exactly where the sending starts.
    ///
    /// It also waits. On iOS whisper runs as a foreground pass after the
    /// recording rather than during it, so the transcript does not exist at the
    /// moment the button is pressed; firing on stop would hand over an empty
    /// one. And iOS will not let a backgrounded app put a sheet up, so a
    /// hand-off whose transcript landed while the phone was in a pocket is
    /// queued and offered at the next launch rather than dropped.
    public var automaticChatGPTHandoff: Bool = false { didSet { persist() } }

    /// Prompts the user wrote and kept, newest last.
    ///
    /// Stored here rather than in a file of their own so they persist and sync
    /// the same way every other preference does, which is what the rest of the
    /// app already relies on.
    public var customPrompts: [CustomPrompt] = [] { didSet { persist() } }

    /// Saves a prompt, or updates the text of one with the same name.
    ///
    /// Returns the stored prompt so the caller can hand it straight to a
    /// hand-off without re-finding it. Blank text saves nothing.
    @discardableResult
    public func saveCustomPrompt(_ text: String, name: String? = nil) -> CustomPrompt? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let resolvedName = (name?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? CustomPrompt.derivedName(from: trimmed)

        // Re-saving the same text is not a new prompt. Without this, a user who
        // reuses a prompt three times ends up with three identical entries in
        // the menu and no way to tell them apart.
        if let index = customPrompts.firstIndex(where: { $0.text == trimmed }) {
            customPrompts[index].name = resolvedName
            return customPrompts[index]
        }
        let prompt = CustomPrompt(name: resolvedName, text: trimmed)
        customPrompts.append(prompt)
        return prompt
    }

    public func renameCustomPrompt(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = customPrompts.firstIndex(where: { $0.id == id })
        else { return }
        customPrompts[index].name = trimmed
    }

    public func deleteCustomPrompt(_ id: UUID) {
        customPrompts.removeAll { $0.id == id }
    }

    // MARK: Meeting detection

    /// What to do when a conferencing app opens the microphone.
    ///
    /// Off by default. An app that starts watching what other applications do
    /// with the microphone should be doing it because it was asked to, not
    /// because it was installed.
    public var meetingDetection: MeetingDetection.Response = .off { didSet { persist() } }

    /// The apps whose microphone use counts as a meeting.
    ///
    /// Seeded from `MeetingDetection.defaultApps` and editable afterwards. The
    /// list is stored in full rather than as a diff against the defaults, so a
    /// user who removes Safari does not get it back in the next release.
    public var meetingApps: [MeetingApp] = MeetingDetection.defaultApps { didSet { persist() } }

    /// What to do when the meeting a recording was started for looks finished.
    ///
    /// Asking rather than stopping, by default. Stopping a recording is the one
    /// action here that cannot be undone by waiting, and the evidence — a
    /// conferencing app that has closed its microphone — is good but not
    /// certain. A prompt costs a click; a wrong automatic stop costs the end of
    /// the meeting.
    public var meetingAutoStop: MeetingEnd.Response = .ask { didSet { persist() } }

    /// How long the conferencing app has to stay off the microphone first.
    ///
    /// See `MeetingEnd.defaultGrace` for why two minutes and why it is the same
    /// two minutes the prompt policy uses.
    public var meetingAutoStopGrace: TimeInterval = MeetingEnd.defaultGrace {
        didSet { persist() }
    }

    /// How long the warning stands before the recording actually stops.
    ///
    /// Separate from the grace period because they answer different questions.
    /// The grace asks whether the meeting is over; this asks how long a person
    /// gets to disagree once it has been decided that it is. Lengthening the
    /// first makes Scribe more certain, lengthening this makes it more
    /// forgiving, and conflating them would mean you could not have one without
    /// the other.
    public var meetingAutoStopCountdown: TimeInterval = MeetingEnd.defaultCountdown {
        didSet { persist() }
    }

    /// Follow the conferencing app's own mute button, where that is possible.
    ///
    /// Off by default, and not out of caution — out of honesty. Whether an
    /// app's mute is visible from outside it depends entirely on how that app
    /// implements mute, and the answer for the commonest case is no.
    ///
    /// Measured on this machine, with a Chromium browser and a page that does
    /// exactly what Google Meet does: `getUserMedia` shows up as the process
    /// starting to run input, `track.stop()` shows up as it stopping, and
    /// `track.enabled = false` — which is what every WebRTC app means by mute —
    /// produces no observable change whatsoever. The stream stays open and the
    /// samples are thrown away inside the process. Four mute/unmute cycles
    /// registered nothing at all.
    ///
    /// Native apps that close the input device on mute are a different matter,
    /// and Zoom is known to be one: `MeetingPromptPolicy.sameCallGap` exists
    /// because Zoom's mute drops and retakes the microphone, and without that
    /// window every unmute looked like a new meeting. For those apps this
    /// works, from the same signal.
    ///
    /// So it is a switch the user turns on knowing it applies to some of their
    /// apps and not others, rather than a feature that claims to mirror mute
    /// and silently does nothing for the browser they spend all day in.
    public var mirrorMeetingMute: Bool = false { didSet { persist() } }

    // `meetingAutoStopIncludesManual` used to live here: an opt-in that
    // extended automatic stopping to recordings the user started by hand. It is
    // gone because it was the wrong shape for the question. Off, it meant that
    // most recordings — the ones people actually make, by pressing Record when
    // a call starts — were never watched at all, so the feature appeared to do
    // nothing and the recording ran until somebody remembered it. On, it was
    // indiscriminate.
    //
    // What replaced it is evidence rather than a preference: automatic stopping
    // applies to any recording during which a watched conferencing app was
    // genuinely using the microphone, whoever started it, and to no other. See
    // `RecordingEngine.isAutoStopEligible`.

    public func addMeetingApp(bundleIdentifier: String, name: String) {
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else { return }
        guard !meetingApps.contains(where: { $0.bundleIdentifier == identifier }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        meetingApps.append(MeetingApp(bundleIdentifier: identifier,
                                      name: trimmedName.isEmpty ? identifier : trimmedName))
    }

    public func removeMeetingApp(_ bundleIdentifier: String) {
        meetingApps.removeAll { $0.bundleIdentifier == bundleIdentifier }
    }

    public func restoreDefaultMeetingApps() {
        meetingApps = MeetingDetection.defaultApps
    }

    /// Name new recordings after the calendar event they fall inside.
    ///
    /// Off until the user turns it on, because turning it on is what triggers
    /// the calendar permission request — and a permission prompt the user did
    /// not ask for is one they refuse.
    public var calendarNaming: Bool = false { didSet { persist() } }
    /// ⌃⌥⌘R starts and stops a recording from any app. Off until somebody wants it, because a key
    /// that works everywhere is taken away from everybody else.
    public var recordKey: Bool = false { didSet { persist() } }

    // MARK: Screen text

    /// Read the text on screen while recording, and keep it with the transcript.
    ///
    /// Off, and it stays off until the user turns it on. That is not the usual
    /// caution about defaults: switching this on is what asks for the Screen
    /// Recording grant, which is among the most serious things macOS will let an
    /// app hold — it is the permission that, in general, allows reading anything
    /// visible. Scribe uses it for one window at a time and says so, but the user
    /// has to be the one who decides that, having been told what it captures at
    /// the moment they are asked rather than in a release note.
    public var screenTextEnabled: Bool = false { didSet { persist() } }

    /// Which window or application the text is read from.
    ///
    /// Defaults to the meeting app rather than to a named one, because that is
    /// the narrowest thing that also works without configuration: the user has
    /// already told Scribe which apps their meetings happen in, and the answer is
    /// derivable from that.
    public var screenTextSource: ScreenTextSource = .meetingApp { didSet { persist() } }

    /// Seconds between frames.
    ///
    /// Two. Slides do not change faster than that and this is the only cost that
    /// scales with the number, so it is the one dial worth having. Anything under
    /// a second is a video recorder wearing a different name.
    public var screenTextInterval: TimeInterval = 2 { didSet { persist() } }

    /// Show what is being read from the screen as it happens.
    ///
    /// On by default, and it is the counterpart to the permission above: an app
    /// holding the screen recording grant should be unmistakable about when it is
    /// using it. macOS puts its own indicator in the menu bar and this does not
    /// fight it — it answers the question the OS indicator raises, which is *what*
    /// is being captured rather than merely that something is.
    public var screenTextShowsLiveIndicator: Bool = true { didSet { persist() } }

    // MARK: Vocabulary

    /// Names, products and jargon the recogniser keeps getting wrong.
    ///
    /// Segregated per language and per script by `Vocabulary` itself; see that
    /// type for why that is not a nicety.
    public var vocabulary = Vocabulary() { didSet { persist() } }

    // MARK: Appearance

    /// Light, dark, or whatever the device is set to.
    ///
    /// Following the system is the default because the OS-wide setting is
    /// already an answer — one that changes at sunset on its own — and an app
    /// that ignores it is overriding a choice the user has made everywhere
    /// else. Light and dark are here for the case where they meant it about
    /// this app in particular.
    ///
    /// Read by the phone only, for now. The stored value is platform-neutral
    /// and the Mac compiles it, but the Mac's appearance is a system-wide
    /// preference with its own control in System Settings, so duplicating it
    /// in Scribe would be a second switch for the same fact.
    public var appearance: AppearancePreference = .system { didSet { persist() } }

    // MARK: Deep transcript

    /// Whether a finished meeting is listened to again, carefully, once the recording is
    /// over. macOS only.
    public var deepTranscript: DeepTranscriptMode {
        get { deepTranscriptChoice ?? .automatic }
        set { deepTranscriptChoice = newValue }
    }

    /// `nil` until the user has chosen. Up to 1.0.6 "off" was written into every settings
    /// file, also for people who had never seen the switch, and so what is stored under the
    /// old name says nothing.
    private var deepTranscriptChoice: DeepTranscriptMode? { didSet { persist() } }

    /// Names and terms the user has put right in a transcript, as they write them.
    public var learnedWords: [String] = [] { didSet { persist() } }

    // MARK: Window state

    /// Which sidebar pane the main window shows.
    ///
    /// Persisted so the window reopens where the user left it, and so the
    /// control channel can drive the interface for verification — a GUI is
    /// otherwise only checkable by eye.
    public var selectedPane: String = "today" { didSet { persist() } }

    /// Which Settings pane was last open.
    ///
    /// Persisted for the same reason `selectedPane` is: Settings should reopen
    /// where it was left, the way System Settings does, and it gives the
    /// control channel a way to put a named pane on screen so that a layout can
    /// be checked rather than taken on trust.
    public var settingsPane: String = "audio" { didSet { persist() } }

    // MARK: Where recordings are kept

    /// The folder recordings are saved in, or `nil` for the default one in
    /// Documents.
    ///
    /// Stored as a plain path because this app is deliberately not sandboxed,
    /// so there is no security-scoped bookmark to keep and an external volume
    /// is reachable the moment it is mounted. `SessionStore` reads the same
    /// key, and decides on each launch whether the folder can actually be
    /// written to.
    public var recordingsDirectory: URL? {
        didSet { persist() }
    }

    /// Where recordings will actually go, which is not the same question: a
    /// chosen folder on a disconnected disk falls back to the default.
    public var effectiveRecordingsDirectory: URL {
        SessionStore.configuredRoot(defaults: defaults)
    }

    /// Set when the chosen folder cannot be reached, for the UI to show.
    public var storageLocationProblem: String? {
        SessionStore.storageLocationProblem(defaults: defaults)
    }

    // MARK: Disk guard

    /// Warn the user below this many bytes free.
    public var diskWarningBytes: Int64 = SettingsDefaults.diskWarningBytes { didSet { persist() } }
    /// Auto-pause below this many bytes free, rather than dying mid-meeting.
    public var diskCriticalBytes: Int64 = SettingsDefaults.diskCriticalBytes { didSet { persist() } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    private func load() {
        isLoading = true
        defer { isLoading = false }
        if defaults.object(forKey: "micEnabled") != nil {
            micEnabled = defaults.bool(forKey: "micEnabled")
        }
        if defaults.object(forKey: "systemAudioEnabled") != nil {
            systemAudioEnabled = defaults.bool(forKey: "systemAudioEnabled")
        }
        if defaults.object(forKey: "micGain") != nil {
            micGain = defaults.float(forKey: "micGain")
        }
        if defaults.object(forKey: "systemAudioGain") != nil {
            systemAudioGain = defaults.float(forKey: "systemAudioGain")
        }
        preferredMicDeviceUID = defaults.string(forKey: "preferredMicDeviceUID")
        if defaults.object(forKey: "segmentDuration") != nil {
            segmentDuration = defaults.double(forKey: "segmentDuration")
        }
        if defaults.object(forKey: "bitRatePerSource") != nil {
            bitRatePerSource = defaults.integer(forKey: "bitRatePerSource")
        }
        // A stored zero is how `persist()` spells "no limit", so it has to be
        // read back as `nil` rather than skipped. Skipping it was harmless
        // while the default was already `nil`; with a two-hour iOS default it
        // would mean a user who chose "Never" got two hours anyway, because
        // the default would win on the next launch.
        if let stored = defaults.object(forKey: "autoStopAfter") as? Double {
            autoStopAfter = stored > 0 ? stored : nil
        }
        if defaults.object(forKey: "keepSegmentsAfterConcat") != nil {
            keepSegmentsAfterConcat = defaults.bool(forKey: "keepSegmentsAfterConcat")
        }
        if defaults.object(forKey: "alwaysListeningEnabled") != nil {
            alwaysListeningEnabled = defaults.bool(forKey: "alwaysListeningEnabled")
        }
        if defaults.object(forKey: "alwaysListeningRetentionDays") != nil {
            // Clamped rather than trusted. This number is the only thing
            // deciding how long a recording survives, and a stored negative —
            // from a corrupted domain or a future migration — would otherwise
            // put the cutoff in the future and expire everything at once.
            alwaysListeningRetentionDays =
                max(0, min(365, defaults.integer(forKey: "alwaysListeningRetentionDays")))
        }
        if let stored = defaults.object(forKey: "alwaysListeningSplitSilence") as? Double,
           stored > 0 {
            alwaysListeningSplitSilence = max(5, min(600, stored))
        }
        if defaults.object(forKey: "alwaysListeningReserveBytes") != nil {
            alwaysListeningReserveBytes =
                Int64(defaults.integer(forKey: "alwaysListeningReserveBytes"))
        }
        // A stored zero is "never turn off", the same way it is for
        // `autoStopAfter`, so it is read back rather than skipped — skipping it
        // would give a user who chose Never an hour instead on the next launch.
        // Anything outside the supported range, including a value left by a
        // build whose ceiling was six hours, is clamped rather than refused.
        if let stored = defaults.object(forKey: "armedStandbyIdleTimeout") as? Double {
            armedStandbyIdleTimeout = ArmedStandbyTimeout.clamp(stored)
        }
        if let raw = defaults.string(forKey: "scriptPreference"),
           let pref = ScriptPreference(rawValue: raw) {
            scriptPreference = pref
        }
        if defaults.object(forKey: "liveTranscriptionEnabled") != nil {
            liveTranscriptionEnabled = defaults.bool(forKey: "liveTranscriptionEnabled")
        }
        if let raw = defaults.string(forKey: "transcriptionEngine"),
           let choice = TranscriptionEngineChoice(rawValue: raw) {
            transcriptionEngine = choice
        }
        if let raw = defaults.string(forKey: "whisperModelID"), !raw.isEmpty {
            whisperModelID = raw
        }
        if let raw = defaults.string(forKey: "transcriptionSource"),
           let value = AudioSource(rawValue: raw) {
            transcriptionSource = value
        }
        if defaults.object(forKey: "languageSwitchAgreements") != nil {
            languageSwitchAgreements = max(1, min(4, defaults.integer(forKey: "languageSwitchAgreements")))
        }
        if let raw = defaults.string(forKey: "languageIDModelID"), !raw.isEmpty {
            languageIDModelID = raw
        }
        if defaults.object(forKey: "automaticallyFetchLanguageIDModel") != nil {
            automaticallyFetchLanguageIDModel = defaults.bool(forKey: "automaticallyFetchLanguageIDModel")
        }
        if defaults.object(forKey: "chatGPTHandoffEnabled") != nil {
            chatGPTHandoffEnabled = defaults.bool(forKey: "chatGPTHandoffEnabled")
        }
        claudePrivacyAcknowledged = defaults.bool(forKey: "claudePrivacyAcknowledged")
        if defaults.object(forKey: "chatGPTPrivacyAcknowledged") != nil {
            chatGPTPrivacyAcknowledged = defaults.bool(forKey: "chatGPTPrivacyAcknowledged")
        }
        if let raw = defaults.string(forKey: "chatGPTWebQueryKey"),
           let key = ChatGPTHandoff.WebQueryKey(rawValue: raw) {
            chatGPTWebQueryKey = key
        }
        if defaults.object(forKey: "automaticChatGPTHandoff") != nil {
            automaticChatGPTHandoff = defaults.bool(forKey: "automaticChatGPTHandoff")
        }
        // A malformed blob is dropped rather than failing the whole load: the
        // rest of the settings are worth more than a corrupted prompt list.
        if let data = defaults.data(forKey: "customPrompts"),
           let decoded = try? JSONDecoder().decode([CustomPrompt].self, from: data) {
            customPrompts = decoded
        }
        if let data = defaults.data(forKey: "vocabulary"),
           let decoded = try? JSONDecoder().decode(Vocabulary.self, from: data) {
            vocabulary = decoded
        }
        recordKey = defaults.bool(forKey: "recordKey")
        if defaults.object(forKey: "calendarNaming") != nil {
            calendarNaming = defaults.bool(forKey: "calendarNaming")
        }
        if let raw = defaults.string(forKey: "meetingDetection"),
           let value = MeetingDetection.Response(rawValue: raw) {
            meetingDetection = value
        }
        // Absent means never edited, so the defaults stand. Present but empty
        // means the user emptied the list, which is a legitimate way of saying
        // "watch nothing" and must survive a relaunch.
        if let data = defaults.data(forKey: "meetingApps"),
           let decoded = try? JSONDecoder().decode([MeetingApp].self, from: data) {
            meetingApps = decoded
        }
        if let raw = defaults.string(forKey: "meetingAutoStop"),
           let value = MeetingEnd.Response(rawValue: raw) {
            meetingAutoStop = value
        }
        // A stored zero would mean "stop the instant the app lets go", which is
        // the one behaviour this feature exists to prevent, so it reads as the
        // default rather than as an instruction.
        if let stored = defaults.object(forKey: "meetingAutoStopGrace") as? Double, stored > 0 {
            meetingAutoStopGrace = stored
        }
        if let stored = defaults.object(forKey: "meetingAutoStopCountdown") as? Double,
           stored > 0 {
            meetingAutoStopCountdown = stored
        }
        if defaults.object(forKey: "mirrorMeetingMute") != nil {
            mirrorMeetingMute = defaults.bool(forKey: "mirrorMeetingMute")
        }
        if defaults.object(forKey: "screenTextEnabled") != nil {
            screenTextEnabled = defaults.bool(forKey: "screenTextEnabled")
        }
        if let data = defaults.data(forKey: "screenTextSource"),
           let decoded = try? JSONDecoder().decode(ScreenTextSource.self, from: data) {
            screenTextSource = decoded
        }
        // A stored zero or a negative would mean a frame every instant, which is
        // the video recorder this feature exists to avoid being.
        if let stored = defaults.object(forKey: "screenTextInterval") as? Double, stored >= 0.5 {
            screenTextInterval = stored
        }
        if defaults.object(forKey: "screenTextShowsLiveIndicator") != nil {
            screenTextShowsLiveIndicator = defaults.bool(forKey: "screenTextShowsLiveIndicator")
        }
        if let raw = defaults.string(forKey: "appearance"),
           let value = AppearancePreference(rawValue: raw) {
            appearance = value
        }
        if let path = defaults.string(forKey: SessionStore.recordingsDirectoryKey),
           !path.isEmpty {
            recordingsDirectory = URL(fileURLWithPath: path, isDirectory: true)
        }
        if let raw = defaults.string(forKey: "settingsPane"), !raw.isEmpty {
            settingsPane = raw
        }
        deepTranscriptChoice = defaults.string(forKey: "improveAfterMeeting").flatMap(DeepTranscriptMode.init(rawValue:))
        learnedWords = defaults.stringArray(forKey: "learnedWords") ?? []
        if let raw = defaults.string(forKey: "selectedPane"), !raw.isEmpty {
            selectedPane = PaneMigration.pane(for: raw)
        }
        if defaults.object(forKey: "diskWarningBytes") != nil {
            diskWarningBytes = Int64(defaults.integer(forKey: "diskWarningBytes"))
        }
        if defaults.object(forKey: "diskCriticalBytes") != nil {
            diskCriticalBytes = Int64(defaults.integer(forKey: "diskCriticalBytes"))
        }
    }

    private func persist() {
        guard !isLoading else { return }
        defaults.set(micEnabled, forKey: "micEnabled")
        defaults.set(systemAudioEnabled, forKey: "systemAudioEnabled")
        defaults.set(micGain, forKey: "micGain")
        defaults.set(systemAudioGain, forKey: "systemAudioGain")
        defaults.set(preferredMicDeviceUID, forKey: "preferredMicDeviceUID")
        defaults.set(segmentDuration, forKey: "segmentDuration")
        defaults.set(bitRatePerSource, forKey: "bitRatePerSource")
        defaults.set(autoStopAfter ?? 0, forKey: "autoStopAfter")
        defaults.set(keepSegmentsAfterConcat, forKey: "keepSegmentsAfterConcat")
        defaults.set(alwaysListeningEnabled, forKey: "alwaysListeningEnabled")
        defaults.set(alwaysListeningRetentionDays, forKey: "alwaysListeningRetentionDays")
        defaults.set(alwaysListeningSplitSilence, forKey: "alwaysListeningSplitSilence")
        defaults.set(armedStandbyIdleTimeout, forKey: "armedStandbyIdleTimeout")
        defaults.set(Int(alwaysListeningReserveBytes), forKey: "alwaysListeningReserveBytes")
        defaults.set(scriptPreference.rawValue, forKey: "scriptPreference")
        defaults.set(liveTranscriptionEnabled, forKey: "liveTranscriptionEnabled")
        defaults.set(transcriptionEngine.rawValue, forKey: "transcriptionEngine")
        defaults.set(whisperModelID, forKey: "whisperModelID")
        defaults.set(transcriptionSource.rawValue, forKey: "transcriptionSource")
        defaults.set(languageSwitchAgreements, forKey: "languageSwitchAgreements")
        defaults.set(languageIDModelID, forKey: "languageIDModelID")
        defaults.set(automaticallyFetchLanguageIDModel, forKey: "automaticallyFetchLanguageIDModel")
        defaults.set(chatGPTHandoffEnabled, forKey: "chatGPTHandoffEnabled")
        defaults.set(chatGPTPrivacyAcknowledged, forKey: "chatGPTPrivacyAcknowledged")
        defaults.set(claudePrivacyAcknowledged, forKey: "claudePrivacyAcknowledged")
        defaults.set(chatGPTWebQueryKey.rawValue, forKey: "chatGPTWebQueryKey")
        defaults.set(automaticChatGPTHandoff, forKey: "automaticChatGPTHandoff")
        if let data = try? JSONEncoder().encode(customPrompts) {
            defaults.set(data, forKey: "customPrompts")
        }
        defaults.set(calendarNaming, forKey: "calendarNaming")
        defaults.set(recordKey, forKey: "recordKey")
        if let data = try? JSONEncoder().encode(vocabulary) {
            defaults.set(data, forKey: "vocabulary")
        }
        defaults.set(meetingDetection.rawValue, forKey: "meetingDetection")
        defaults.set(screenTextEnabled, forKey: "screenTextEnabled")
        defaults.set(screenTextInterval, forKey: "screenTextInterval")
        defaults.set(screenTextShowsLiveIndicator, forKey: "screenTextShowsLiveIndicator")
        if let data = try? JSONEncoder().encode(screenTextSource) {
            defaults.set(data, forKey: "screenTextSource")
        }
        if let data = try? JSONEncoder().encode(meetingApps) {
            defaults.set(data, forKey: "meetingApps")
        }
        defaults.set(meetingAutoStop.rawValue, forKey: "meetingAutoStop")
        defaults.set(meetingAutoStopGrace, forKey: "meetingAutoStopGrace")
        defaults.set(meetingAutoStopCountdown, forKey: "meetingAutoStopCountdown")
        defaults.set(mirrorMeetingMute, forKey: "mirrorMeetingMute")
        defaults.set(appearance.rawValue, forKey: "appearance")
        if let deepTranscriptChoice { defaults.set(deepTranscriptChoice.rawValue, forKey: "improveAfterMeeting") } else { defaults.removeObject(forKey: "improveAfterMeeting") }
        defaults.set(learnedWords, forKey: "learnedWords")
        defaults.set(selectedPane, forKey: "selectedPane")
        defaults.set(settingsPane, forKey: "settingsPane")
        // Removed rather than set to empty, so "no choice" and "chose the
        // default" stay the same state and `configuredRoot` has one thing to
        // check.
        if let path = recordingsDirectory?.path(percentEncoded: false) {
            defaults.set(path, forKey: SessionStore.recordingsDirectoryKey)
        } else {
            defaults.removeObject(forKey: SessionStore.recordingsDirectoryKey)
        }
        defaults.set(Int(diskWarningBytes), forKey: "diskWarningBytes")
        defaults.set(Int(diskCriticalBytes), forKey: "diskCriticalBytes")
    }

    /// Immutable snapshot safe to hand to the audio engine off the main actor.
    public var snapshot: SettingsSnapshot {
        SettingsSnapshot(micEnabled: micEnabled,
                         systemAudioEnabled: systemAudioEnabled,
                         micGain: micGain,
                         systemAudioGain: systemAudioGain,
                         preferredMicDeviceUID: preferredMicDeviceUID,
                         segmentDuration: segmentDuration,
                         bitRatePerSource: bitRatePerSource,
                         autoStopAfter: autoStopAfter,
                         keepSegmentsAfterConcat: keepSegmentsAfterConcat,
                         diskWarningBytes: diskWarningBytes,
                         diskCriticalBytes: diskCriticalBytes)
    }
}

/// Which appearance the interface is drawn in.
///
/// Carries no SwiftUI type on purpose. `ScribeCore` is linked by the
/// transcription probe and the command-line verifier as well as by the two
/// apps, and a `ColorScheme` stored here would pull SwiftUI into targets that
/// have no interface at all. The translation — `system` meaning "no override"
/// — belongs next to the view that applies it.
public enum AppearancePreference: String, Sendable, Codable, CaseIterable {
    case system
    case light
    case dark

    public var displayName: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// When the deep transcript runs by itself.
public enum DeepTranscriptMode: String, Sendable, Codable, CaseIterable {
    case off
    case automatic

    /// Whether a recording that has just finished should be improved unasked.
    ///
    /// Always Listening is left out. It makes dozens of short recordings a day,
    /// and improving all of them would keep the machine busy until evening for
    /// conversations nobody is going to read.
    public func covers(_ session: Session) -> Bool {
        self == .automatic && !session.isAlwaysListening && !session.tracks.isEmpty
    }
}

/// How to divide work between the two engines.
public enum TranscriptionEngineChoice: String, Sendable, Codable, CaseIterable {
    /// Apple for English and as the language detector, whisper for Hindustani.
    /// The default on a phone, where running whisper for everything would be hard on
    /// the battery.
    case dualRouted
    /// Apple only. Instant, but Hindustani comes back romanized, because no
    /// Apple locale on this OS build can emit Nastaliq or Devanagari.
    case appleOnly
    /// whisper writes every line, in every language. The default on a Mac. Apple's
    /// recogniser still finds where people speak and shows a preview until whisper's
    /// words arrive.
    case whisperOnly

    public var displayName: String {
        switch self {
        case .dualRouted: "Apple for English, Whisper for the rest"
        case .appleOnly: "Apple only"
        case .whisperOnly: "Whisper"
        }
    }

    public var explanation: String {
        switch self {
        case .dualRouted:
            "Apple writes English as you speak. Whisper writes Urdu and Hindi a moment later."
        case .appleOnly:
            "The quickest, and Urdu and Hindi are written in Roman letters."
        case .whisperOnly:
            "Whisper writes every line, in English, Urdu and Hindi. You see a quick guess first, and Whisper's words a moment later."
        }
    }

    public var usesWhisper: Bool { self != .appleOnly }
}

public struct SettingsSnapshot: Sendable {
    public var micEnabled: Bool
    public var systemAudioEnabled: Bool
    public var micGain: Float
    public var systemAudioGain: Float
    public var preferredMicDeviceUID: String?
    public var segmentDuration: TimeInterval
    public var bitRatePerSource: Int
    public var autoStopAfter: TimeInterval?
    public var keepSegmentsAfterConcat: Bool
    public var diskWarningBytes: Int64
    public var diskCriticalBytes: Int64

    public init(micEnabled: Bool = true,
                systemAudioEnabled: Bool = SettingsDefaults.systemAudioEnabled,
                micGain: Float = 1.0,
                systemAudioGain: Float = 1.0,
                preferredMicDeviceUID: String? = nil,
                segmentDuration: TimeInterval = SettingsDefaults.segmentDuration,
                bitRatePerSource: Int = 64_000,
                autoStopAfter: TimeInterval? = SettingsDefaults.autoStopAfter,
                keepSegmentsAfterConcat: Bool = false,
                diskWarningBytes: Int64 = SettingsDefaults.diskWarningBytes,
                diskCriticalBytes: Int64 = SettingsDefaults.diskCriticalBytes) {
        self.micEnabled = micEnabled
        self.systemAudioEnabled = systemAudioEnabled
        self.micGain = micGain
        self.systemAudioGain = systemAudioGain
        self.preferredMicDeviceUID = preferredMicDeviceUID
        self.segmentDuration = segmentDuration
        self.bitRatePerSource = bitRatePerSource
        self.autoStopAfter = autoStopAfter
        self.keepSegmentsAfterConcat = keepSegmentsAfterConcat
        self.diskWarningBytes = diskWarningBytes
        self.diskCriticalBytes = diskCriticalBytes
    }
}
