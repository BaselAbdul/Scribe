import Foundation

/// Tuning for Always Listening, gathered in one place because the numbers only
/// make sense against each other.
///
/// The three that matter are `preRollSeconds`, `onsetSeconds` and
/// `splitAfterSilenceSeconds`, and the first two are related: onset detection
/// deliberately waits for a few frames of speech before committing, so the
/// pre-roll has to be longer than that wait or the delay it introduces would be
/// the very clipping the pre-roll exists to prevent.
public struct AlwaysListeningTuning: Sendable, Equatable {

    /// How much audio from *before* the first detected word is kept.
    ///
    /// Two seconds covers the onset wait below with room to spare, and costs
    /// 384 KB of resident memory at 48 kHz mono Float32 — small enough not to
    /// think about, which is the point: a pre-roll that had to be rationed
    /// would get tuned down until it stopped working.
    public var preRollSeconds: TimeInterval = 2.0

    /// Energy frame size. Matches the mixer's 100 ms tick so a conversation in
    /// progress can be judged from the level meter that is already being
    /// computed, rather than by measuring the same audio a second time.
    public var frameSeconds: TimeInterval = 0.1

    /// Continuous speech needed to open a conversation.
    ///
    /// Guards against a door, a cough or a keyboard starting a recording. Three
    /// frames is 0.3 s, which is roughly one syllable — short enough that a
    /// single word still opens a conversation, long enough that an impulse does
    /// not. Whatever is spoken during the wait is not lost: it is already in the
    /// pre-roll.
    public var onsetSeconds: TimeInterval = 0.3

    /// Silence that ends a conversation.
    ///
    /// This is the split control, and it is a judgement rather than a
    /// measurement. Too short and one conversation is chopped into fragments
    /// across every natural pause — someone thinking, or reading something out.
    /// Too long and two unrelated conversations an hour apart are welded into
    /// one session with a long silence in the middle.
    ///
    /// 25 s is well past any pause inside a conversation and well short of the
    /// gap between two of them. It is also the trailing silence each session
    /// carries, since recording continues until the gap has been observed:
    /// 25 s of AAC is about 200 KB, which is the price of not clipping the
    /// last sentence.
    public var splitAfterSilenceSeconds: TimeInterval = 25

    /// How long after the microphone opens before an onset is acted on.
    ///
    /// The adaptive floor needs a few seconds to learn a room, and until it has,
    /// `absoluteSpeechFloor` is the only thing standing between a loud room and
    /// a recording of it. Discarding onsets for the first couple of seconds
    /// costs nothing — the floor still learns from that audio, and the pre-roll
    /// is longer than the window — and it stops arming the mode in a noisy
    /// place from immediately producing one junk conversation.
    public var settleSeconds: TimeInterval = 2.0

    /// A conversation shorter than this is discarded rather than saved.
    public var minimumConversationSeconds: TimeInterval = 4

    /// Speech a conversation must contain to be worth keeping, in seconds.
    ///
    /// Separate from the duration floor because they catch different things:
    /// the duration floor drops a session that barely started, and this drops
    /// one that ran for a minute of clattering with nobody talking.
    public var minimumSpeechSeconds: TimeInterval = 1.5

    /// How far above the measured noise floor a frame has to sit to count as
    /// speech. 4x is about 12 dB.
    public var speechFloorMultiple: Double = 4.0

    /// Absolute floor, below which nothing counts as speech however quiet the
    /// room is.
    ///
    /// The value is the same 0.004 the language router's silence gate uses, but
    /// it is no longer the same *number*: the router's is calibrated against
    /// synthesised audio whose silence is exactly zero, and this one has now
    /// been measured against this machine's own microphone in a real room.
    /// Keeping it at 0.004 is a result, not an inheritance.
    ///
    /// Measured by `Scripts/calibrate-speech-floor.sh`, 137 s of a quiet room
    /// and 33 s of speech at a natural distance, down both paths that feed this
    /// gate — the listening gate's own frames and the mixer's level meter while
    /// a conversation runs. The two agree, which is the control:
    ///
    /// | | median | p95 | p99 | max |
    /// |---|---|---|---|---|
    /// | quiet, listening gate | 5.5e-08 | 2.2e-05 | 1.7e-04 | 3.3e-04 |
    /// | quiet, mixer meter | 6.0e-08 | 2.3e-05 | 1.3e-04 | 3.4e-04 |
    /// | speech | 1.0e-02 | 1.5e-02 | 1.6e-02 | 1.6e-02 |
    ///
    /// Two things in there were believed and are wrong. The room's noise floor
    /// is 5.5e-08, not the ~3e-06 previously assumed, so the absolute floor
    /// dominates the adaptive one by nearly five orders of magnitude rather
    /// than three. And speech is 0.010, not the 0.03 that was assumed, so the
    /// margin is 2.6x rather than 7.5x — real, but a third of what it was
    /// thought to be.
    ///
    /// What decides the value is runs, not levels, because a conversation opens
    /// on `onsetSeconds` of *consecutive* frames over the bar and not on a loud
    /// one. Swept across candidates on that material, every value from 5e-04 to
    /// 1.2e-02 produced zero runs of quiet long enough to open a conversation
    /// and kept runs of speech long enough to open one — a safe window spanning
    /// 24x, with 0.004 near its geometric centre. In margins: room noise would
    /// have to be 12x louder than the loudest quiet frame ever measured to open
    /// a conversation, and speech would have to be about 3x quieter than
    /// measured before it stopped opening one.
    ///
    /// It errs slightly towards the room rather than towards the voice, which
    /// is the correct side to err on: missing a quiet sentence costs one
    /// sentence, and recording an empty room costs the disk and the user's
    /// trust in the mode.
    ///
    /// The caveat, stated because it is the kind of thing this comment exists
    /// to stop happening again: the speech was produced by `say` through this
    /// machine's speakers about 40 cm from the microphone. That is a real
    /// acoustic path — speaker, air, microphone, preamp — and not a synthesised
    /// waveform, which is the property that was missing before. It is still not
    /// a human voice, and a quiet talker further away would measure lower.
    ///
    /// Here this is only the lower of two bounds; `speechFloorMultiple` against
    /// the measured floor is what decides in a room noisier than 1e-03, which
    /// is where the adaptive floor finally takes over.
    public var absoluteSpeechFloor: Double = 0.004

    public init() {}
}

/// Decides where one conversation ends and the next begins, from a stream of
/// energy measurements.
///
/// Pure and synchronous so the decision that governs what reaches the disk can
/// be tested directly, rather than only by talking at a microphone and hoping.
///
/// Why an energy envelope for the microphone rather than a recogniser: the
/// Speech framework's speech modules only exist on a running `SpeechAnalyzer`,
/// so consuming one *while merely armed* would mean keeping the whole
/// recognition graph alive for every hour of the day — which is the battery
/// and thermal cost that per-conversation transcription exists to avoid. The envelope is what the language router's windower already uses for
/// the same job, and it costs a multiply-accumulate per sample.
///
/// The second source is a different trade, and it comes in through
/// `systemSpeech` below rather than as a second energy channel. See `append`.
public struct SpeechSplitter: Sendable {

    public enum Event: Sendable, Equatable {
        /// Speech began. `at` is the time of the first speech frame, which is
        /// `onsetSeconds` in the past by the time this is reported — the caller
        /// is expected to reach back into its pre-roll for it.
        case conversationBegan(at: TimeInterval)
        /// The silence gap ran long enough to end the conversation.
        ///
        /// `lastVoiceAt` is where the audio stopped being interesting, and
        /// `voicedSeconds` is how much of the conversation contained speech.
        /// The latter is carried in the event rather than left to be read off
        /// the splitter afterwards, because that ordering is a trap: the same
        /// call that reports the end also clears the running total for the next
        /// conversation, so a caller that read the property one line later got
        /// zero — and zero means "discard this as silence".
        case conversationEnded(at: TimeInterval,
                               lastVoiceAt: TimeInterval,
                               voicedSeconds: TimeInterval)
    }

    public enum Phase: Sendable, Equatable {
        case quiet
        case speaking
    }

    public private(set) var phase: Phase = .quiet
    /// Seconds of speech seen since the current conversation began.
    public private(set) var voicedSeconds: TimeInterval = 0
    /// The noise floor as currently measured, exposed so the interface can show
    /// what the gate is actually comparing against.
    public private(set) var noiseFloor: Double = 0
    /// Time of the most recent speech frame, on this splitter's own clock.
    public private(set) var lastVoiceTime: TimeInterval = 0
    /// Total audio measured, so a caller can place events on its own timeline.
    public private(set) var elapsed: TimeInterval = 0

    private let tuning: AlwaysListeningTuning
    private var speechRun: TimeInterval = 0
    private var silenceRun: TimeInterval = 0
    private var hasFloorEstimate = false

    public init(tuning: AlwaysListeningTuning = AlwaysListeningTuning()) {
        self.tuning = tuning
    }

    /// The level a frame has to beat to count as speech.
    public var speechThreshold: Double {
        max(tuning.absoluteSpeechFloor, noiseFloor * tuning.speechFloorMultiple)
    }

    /// Feeds one frame's microphone RMS, and whether the *other* source was
    /// carrying speech over the same stretch, returning whatever that decided.
    ///
    /// One frame in, at most one event out: a frame cannot both end a
    /// conversation and begin the next, because ending one requires a long
    /// silence and beginning one requires speech.
    ///
    /// `duration` is how much audio the measurement covers, and it is a
    /// parameter rather than `tuning.frameSeconds` because the two callers do
    /// not agree on it. While the mode is idle the frames come from the
    /// listening gate and are exactly one frame each; while a conversation is
    /// running they are samples of the mixer's level meter taken by a timer,
    /// and a timer that slips would otherwise let the splitter's idea of
    /// elapsed time drift away from the clock — ending conversations early on a
    /// loaded machine, which is precisely when it would be least welcome.
    ///
    /// `systemSpeech` is the asymmetric half of this, and the asymmetry is the
    /// whole design:
    ///
    /// * **It cannot open a conversation.** Only the microphone does that, so
    ///   arming the mode and then watching a film does not start recording it.
    ///   The guard below tests `micSpeech`, not `holdsOpen`, and does so
    ///   whether or not anything is feeding this parameter.
    /// * **It can keep one open.** On a call where the user listens more than
    ///   they talk, the microphone goes quiet for far longer than the split gap
    ///   while the other participants are still speaking. Judging that on the
    ///   microphone alone chops a meeting into fragments and throws away
    ///   exactly the parts where the user was listening — which for a meeting
    ///   recorder is most of what it was wanted for.
    ///
    /// It is a `Bool` rather than a second energy figure on purpose, and the
    /// caller is expected to fill it from a speech recogniser rather than
    /// from loudness. System-audio *energy* would hold a conversation open through
    /// music, a video, or a notification sound, and quietly fill the disk with
    /// a recording of a playlist. The question that keeps a conversation alive
    /// has to be "is somebody talking", not "is something audible".
    public mutating func append(energy: Double,
                                duration: TimeInterval,
                                systemSpeech: Bool = false) -> Event? {
        let step = max(0, duration)
        elapsed += step
        let micSpeech = energy >= speechThreshold
        // The floor is a property of the room, so it learns from the
        // microphone's own verdict. Feeding it `holdsOpen` would stop it
        // tracking downward through a stretch where the user is silent and the
        // other end of a call is talking — which is the longest quiet the
        // microphone ever sees, and so the best chance it gets to measure the
        // room.
        updateNoiseFloor(with: energy, isSpeech: micSpeech, duration: step)

        // Either source keeps the conversation alive.
        let holdsOpen = micSpeech || systemSpeech

        // `speechRun` is the onset counter, so it only ever counts microphone
        // speech: it is the thing the `.quiet` branch tests against.
        if micSpeech { speechRun += step } else { speechRun = 0 }

        if holdsOpen {
            silenceRun = 0
            lastVoiceTime = elapsed
        } else {
            silenceRun += step
        }

        switch phase {
        case .quiet:
            guard micSpeech, speechRun >= tuning.onsetSeconds - 1e-9 else { return nil }
            phase = .speaking
            voicedSeconds = speechRun
            return .conversationBegan(at: elapsed - speechRun)

        case .speaking:
            // Speech from either source counts towards the total the discard
            // rule judges a conversation on. A meeting the user mostly listened
            // to is not an empty conversation, and counting the microphone
            // alone would delete it for containing nothing.
            if holdsOpen { voicedSeconds += step }
            guard silenceRun >= tuning.splitAfterSilenceSeconds - 1e-9 else { return nil }
            phase = .quiet
            let event = Event.conversationEnded(at: elapsed,
                                                lastVoiceAt: lastVoiceTime,
                                                voicedSeconds: voicedSeconds)
            voicedSeconds = 0
            silenceRun = 0
            return event
        }
    }

    /// Tracks the quietest thing the room does, with a slow upward leak.
    ///
    /// Downward is immediate and upward is slow, which is the right asymmetry:
    /// a room that goes quiet should be believed at once, whereas a room that
    /// gets noisier should not be allowed to raise the bar fast enough to
    /// swallow the speech that is raising it. Speech frames are excluded from
    /// the upward leak entirely for the same reason — a long monologue would
    /// otherwise talk the floor up to its own level and read as silence.
    /// Seeded from the first frame, which is a real compromise rather than an
    /// oversight, and worth naming in both directions.
    ///
    /// Arming the mode mid-sentence seeds the floor at speech level, putting the
    /// bar above the voice that set it, and the gate is briefly deaf. What makes
    /// that acceptable is the recovery: downward tracking is instant, so the
    /// first quieter frame fixes it, and in real speech a gap between words is
    /// never more than a syllable away. The pre-roll covers the deaf interval.
    ///
    /// Erring this way round is the safe direction. Seeding low instead would
    /// read a noisy room as somebody talking and record it all day, which is
    /// the failure this mode exists to avoid.
    private mutating func updateNoiseFloor(with energy: Double,
                                           isSpeech: Bool,
                                           duration: TimeInterval) {
        guard hasFloorEstimate else {
            noiseFloor = energy
            hasFloorEstimate = true
            return
        }
        if energy < noiseFloor {
            noiseFloor = energy
        } else if !isSpeech {
            // ~2% per 100 ms of audio, scaled by the frame actually measured so
            // the rate is per second of room rather than per call. A floor that
            // has to climb tenfold takes about two minutes: slower than any
            // conversation starts, faster than a room stays misjudged.
            let rate = min(1.0, 0.02 * (duration / 0.1))
            noiseFloor += (energy - noiseFloor) * rate
        }
    }

    /// Forgets the conversation in progress without emitting an event.
    ///
    /// For the caller that has decided on its own to stop — a user pause, or
    /// the disk filling — where the conversation is being ended by something
    /// other than silence and re-reporting it would double-count.
    public mutating func reset() {
        phase = .quiet
        voicedSeconds = 0
        speechRun = 0
        silenceRun = 0
    }
}

/// Which always-listening recordings have aged out.
///
/// A free function over sessions rather than a method on a store, so the rule
/// can be tested against hand-built sessions including the ones it must refuse
/// to touch.
public enum AlwaysListeningRetention {

    /// Sessions this mode created that are older than `retentionDays`.
    ///
    /// Three separate refusals, and all three matter more than the deletion
    /// does:
    ///
    /// - A session whose `origin` is not exactly `.alwaysListening` is never
    ///   returned. That covers `.manual` and, importantly, `nil` — every
    ///   session recorded before this field existed, which is all of the
    ///   user's real recordings.
    /// - A non-positive `retentionDays` means keep everything, so a settings
    ///   field that somehow reads as zero deletes nothing rather than
    ///   everything.
    /// - The comparison is strictly older-than against a cutoff computed from
    ///   whole days, so a session is never removed on the day it ages out.
    public static func expiredSessionIDs(in sessions: [Session],
                                         now: Date = Date(),
                                         retentionDays: Int) -> [UUID] {
        guard retentionDays > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        return sessions
            .filter { $0.origin == .alwaysListening && $0.createdAt < cutoff }
            .map(\.id)
    }
}
