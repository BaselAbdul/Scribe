import Foundation

/// Decides which language was spoken and therefore which engine owns the text.
///
/// There are two evidence sources, and which one leads is the whole point of
/// this type.
///
/// **Acoustic language ID, when a model is available.** Whisper's own language
/// identification run over short rolling windows of raw audio, arriving about
/// seven times a second and about 33 ms after the audio it describes. This is
/// the trigger: `observe(_:)` is what moves the committed language.
///
/// **Apple's per-token `transcriptionConfidence`, always.** Measured on this
/// machine, an English utterance scores 0.83–0.999 and a Hindustani one
/// 0.042–0.58, which is a wide enough gap to classify on. But the attribute is
/// attached only to *final* results and the transcriber finalises roughly every
/// three seconds, so on its own it put a floor of about 2.8 s under detection.
/// It is therefore demoted to confirmation whenever acoustic routing is live —
/// it can strengthen or contradict a decision after the fact, but it no longer
/// waits to make one. With no language-ID model downloaded it goes back to
/// being the trigger, unchanged, so the app degrades to its previous behaviour
/// rather than to none.
///
/// Deliberately a plain struct with no dependency on audio, Speech or whisper.
/// The hysteresis is the part most likely to be wrong in a way that only shows
/// up in a real meeting, so it is written to be exhaustively unit-testable
/// without recording anything.
public struct LanguageRouter: Sendable {

    public struct Configuration: Sendable {
        /// At or below this mean confidence, the utterance reads as Hindustani.
        public var hindustaniCeiling: Double = 0.60
        /// At or above this mean confidence, it reads as English.
        public var englishFloor: Double = 0.84
        /// How much a challenger must beat the incumbent by before it counts
        /// as disagreeing at all. Without a margin, noise around the midpoint
        /// produces a stream of alternating challengers.
        public var switchMargin: Double = 0.15
        /// Consecutive agreeing utterances required to commit a switch. Two is
        /// the point of the whole mechanism: one stray foreign word must not
        /// move the committed language.
        public var agreementsRequired: Int = 2
        /// Below this lexicon strength, an Urdu/Hindi call is reported as a
        /// coin flip rather than a confident answer.
        public var registerEvidenceThreshold: Double = 0.34
        /// Where to land when the register evidence is genuinely balanced.
        public var scriptPreference: ScriptPreference = .urduNastaliq
        /// Utterances shorter than this carry too few tokens to be evidence
        /// about anything, so they are routed with the committed language and
        /// excluded from the hysteresis count. A single word like "okay" in the
        /// middle of Urdu speech is the canonical case.
        public var minimumEvidenceDuration: TimeInterval = 0.35
        /// Tokens below this count are likewise treated as weak evidence.
        public var minimumEvidenceTokens: Int = 2

        // MARK: Acoustic routing

        /// Whether acoustic language ID is driving the family decision.
        ///
        /// Set by the coordinator once a language-ID model has actually loaded,
        /// not merely been asked for. While false, `classify` keeps its old
        /// authority over the committed language, which is what makes a missing
        /// model a graceful degradation instead of a silent loss of switching.
        public var usesAcousticRouting: Bool = false
        /// Agreeing acoustic windows required to commit a switch.
        ///
        /// Two, the same number as the old rule, but it now counts *windows*
        /// rather than utterances: windows arrive every 0.15 s and utterances
        /// every three seconds, which is essentially the whole latency
        /// difference. One is not enough — the windows the model gets wrong are
        /// isolated, so requiring a pair is what removes them — and three costs
        /// 0.15 s on the median and 0.30 s on the worst case for no measured
        /// gain in stability on any of the five test clips.
        public var acousticVotesRequired: Int = 2
        /// Voiced audio the challenger must account for before a switch commits.
        ///
        /// This is what replaces "two utterances" as the stray-word guard, and
        /// for that specific failure it is the stronger of the two: a vote count
        /// can be reached inside a single word because successive windows
        /// overlap, whereas a second of voiced audio cannot be. Set from the
        /// stray-word clip, whose Urdu word is 0.74 s long.
        ///
        /// The trade is explicit and worth stating: this no longer guarantees
        /// that a *single word* cannot move the committed language, only that
        /// one shorter than 1.05 s cannot. See `Scripts/make-stability-audio.sh`,
        /// which includes a deliberately drawn-out word to find that edge.
        public var acousticMinimumVoicedSeconds: TimeInterval = 1.05
        /// Minimum share of the 99-language posterior landing on English or
        /// Hindustani for a window to count as evidence at all.
        ///
        /// Low on purpose. It is here to reject windows where the model
        /// recognised neither family — the calibration produced windows putting
        /// 96% of their mass on Russian and Polish — and *not* to reject windows
        /// that were merely uncertain. Raising it to 0.60 looked prudent and
        /// measured worse: those windows were mostly voting correctly, and
        /// discarding them pushed the worst-case switch from 1.44 s to 1.74 s.
        /// The `acousticMargin` check below is what handles genuine uncertainty.
        public var acousticFamilyMassFloor: Double = 0.15
        /// The same floor for an *English* vote, and deliberately much higher.
        ///
        /// The asymmetry is not a hedge, it is a measured property of the model:
        /// whisper answers "English" for audio it cannot place. Given a 440 Hz
        /// tone, `tiny` returns `en=0.38` with the rest scattered over Korean,
        /// Chinese and Japanese, which renormalises to a 0.94 vote for English.
        /// On a recording that starts in English that error is invisible because
        /// English is already committed. On one that starts in Urdu it is not:
        /// the `noisebreak` stability clip — Urdu, a tone, noise, Urdu — dropped
        /// the committed language to English 1.1 s into the tone and romanised
        /// everything until Urdu had been re-established, which took another
        /// 1.15 s after speech resumed.
        ///
        /// Genuine English windows measure 0.93 and above on the calibration
        /// clip, so this sits with wide margin on both sides. There is no
        /// matching floor for Hindustani because the failure is not symmetric:
        /// unrecognised audio does not come back as Hindi.
        public var acousticEnglishMassFloor: Double = 0.70
        /// How decisively a window must lean before it is evidence, as
        /// `|p(en) - 0.5| * 2`.
        ///
        /// This was 0.50, and 0.50 was calibrated on synthesised speech. At a
        /// 1.5 s window the model made exactly one mistake over 103 labelled
        /// windows on that clip and its margin was 0.23, so any floor above 0.23
        /// swept the board and 0.50 was chosen "for headroom, which cost nothing
        /// measurable". On synthetic audio that was true. On a real meeting it
        /// was the single largest cause of the router having nothing to say.
        ///
        /// Measured over 200 windows of a real English-and-Urdu meeting whose
        /// Hindustani stretches are known — they are the segments whisper was
        /// asked to render in `ur`/`hi` and did, in Nastaliq, which is a
        /// statement about the audio rather than about the router:
        ///
        ///     margin  informative  correct  wrong  accuracy
        ///      0.50       104          98      6    94.2%
        ///      0.40       116         110      6    94.8%
        ///      0.30       124         118      6    95.2%
        ///      0.20       132         126      6    95.5%
        ///
        /// The wrong count does not move. Every window this gate was rejecting
        /// that would have voted *English* over Urdu audio is already caught by
        /// `acousticEnglishMassFloor`, which on the same data rejected 18 windows
        /// of which 18 would have been wrong — a gate earning its keep exactly.
        /// What the margin gate was uniquely throwing away was correct Hindustani
        /// votes: 38 of them, against 18 wrong ones it was also catching.
        ///
        /// So this is not a threshold loosened to make a test pass. Lowering it
        /// raises coverage *and* accuracy at the same time, because the two gates
        /// overlapped and this was the redundant one. The real-speech reason is
        /// plain enough in hindsight: synthetic clips are one clean voice at a
        /// time, and a meeting is overlapped, quiet and accented, so genuine
        /// Hindustani frequently reads as a 0.3–0.5 lean rather than a 0.9 one.
        ///
        /// 0.30 rather than 0.20 deliberately. It sits above the one error the
        /// synthetic calibration found, at 0.23, so the original measurement is
        /// still respected; it recovers 20 of the 38 lost votes; and it does not
        /// tune the last two percent against a single recording. The stability
        /// clips in `verify-transcription.sh` — stray words, tone, noise,
        /// six-way alternation — are what bound how low this can go, and they
        /// are checked at this value.
        public var acousticMargin: Double = 0.30

        public init() {}
    }

    /// One utterance's worth of evidence, as gathered from the Apple engine.
    public struct Observation: Sendable {
        public let id: UUID
        /// Mean of the per-token `transcriptionConfidence` values over the
        /// utterance.
        public let meanConfidence: Double
        public let tokenCount: Int
        /// Apple's text. Romanized for Hindustani speech, which is exactly why
        /// the register lexicon scores romanized forms.
        public let text: String
        public let startMediaTime: TimeInterval
        public let endMediaTime: TimeInterval
        public let source: AudioSource
        /// What acoustic language ID said about *this utterance's own time
        /// range*, when it was running.
        ///
        /// Not the same thing as the committed language, and the difference is
        /// worth a paragraph. A switch commits about 1.25 s after the new
        /// language starts, so the phrase that *contains* the switch arrives
        /// while English is still committed and would be tagged English — the
        /// first second of every Urdu passage coming back romanized. Because
        /// language ID timestamps its evidence, that phrase can instead be
        /// tagged from the windows that overlap it, which is both faster and
        /// more accurate than the committed state. Committed language still
        /// governs *stability*; this governs what the words in front of you are.
        public let acousticFamily: Family?
        /// Mean margin of the windows behind `acousticFamily`, 0...1.
        public let acousticConfidence: Double

        public var duration: TimeInterval { max(0, endMediaTime - startMediaTime) }

        public init(id: UUID = UUID(),
                    meanConfidence: Double,
                    tokenCount: Int,
                    text: String,
                    startMediaTime: TimeInterval,
                    endMediaTime: TimeInterval,
                    source: AudioSource = .microphone,
                    acousticFamily: Family? = nil,
                    acousticConfidence: Double = 0) {
            self.id = id
            self.meanConfidence = meanConfidence
            self.tokenCount = tokenCount
            self.text = text
            self.startMediaTime = startMediaTime
            self.endMediaTime = endMediaTime
            self.source = source
            self.acousticFamily = acousticFamily
            self.acousticConfidence = acousticConfidence
        }
    }

    /// Coarse acoustic call, before the Urdu/Hindi register question.
    public enum Family: String, Sendable, Equatable {
        case english
        case hindustani
    }

    /// One language-ID window's worth of acoustic evidence.
    ///
    /// Carries no text and no register information, and that is deliberate:
    /// this signal decides English versus Hindustani and nothing else. Urdu
    /// versus Hindi is a lexical question — they are the same spoken language —
    /// and a prior investigation established that whisper's own confidence
    /// favours Hindi on every clip including genuinely Urdu ones. Letting this
    /// vote on register would reintroduce that bias.
    public struct AcousticVote: Sendable {
        public let windowStartMediaTime: TimeInterval
        public let windowEndMediaTime: TimeInterval
        /// Probability of English against Hindustani, renormalised over just
        /// those two.
        public let englishProbability: Double
        /// Share of the full 99-language posterior that landed on either
        /// family. Low means "not confident it was either", which is what
        /// abstention is keyed off.
        public let familyMass: Double
        /// English's own absolute share of that posterior.
        public let englishMass: Double
        /// Voiced seconds inside this window.
        public let voicedSeconds: TimeInterval
        /// Voiced seconds in the recording so far, monotonic.
        public let cumulativeVoicedSeconds: TimeInterval

        public init(windowStartMediaTime: TimeInterval,
                    windowEndMediaTime: TimeInterval,
                    englishProbability: Double,
                    familyMass: Double,
                    englishMass: Double,
                    voicedSeconds: TimeInterval,
                    cumulativeVoicedSeconds: TimeInterval) {
            self.windowStartMediaTime = windowStartMediaTime
            self.windowEndMediaTime = windowEndMediaTime
            self.englishProbability = englishProbability
            self.familyMass = familyMass
            self.englishMass = englishMass
            self.voicedSeconds = voicedSeconds
            self.cumulativeVoicedSeconds = cumulativeVoicedSeconds
        }

        public var family: Family { englishProbability >= 0.5 ? .english : .hindustani }
        /// Distance from a coin flip, doubled, so 0 is undecided and 1 certain.
        public var margin: Double { abs(englishProbability - 0.5) * 2 }
    }

    public struct AcousticDecision: Sendable, Equatable {
        /// What this window sounded like, whether or not it was acted on.
        public let observedFamily: Family
        public let committedFamily: Family
        public let committedLanguage: TranscriptLanguage
        /// True on the window where the committed family actually moved.
        public let didCommitSwitch: Bool
        /// The window carried too little evidence to count either way.
        public let isAbstention: Bool
        /// Media time at which the challenging language is believed to have
        /// started: the beginning of the first window that voted for it.
        ///
        /// A conservative estimate rather than a precise one. That window may
        /// hold a fraction of the previous language at its front, so the true
        /// switch is at or after this — meaning the latency computed from it is
        /// an upper bound, which is the safe direction to be wrong in.
        public let challengerStartMediaTime: TimeInterval?
        public let challengerVoicedSeconds: TimeInterval
        public let challengerVotes: Int
        public let rationale: String
    }

    public struct Decision: Sendable, Equatable {
        public let utteranceID: UUID
        /// What to tag and route *this* utterance as. May differ from
        /// `committedLanguage`: a single foreign word is still transcribed in
        /// its own language, it just does not move the committed state.
        public let language: TranscriptLanguage
        /// Certainty in `language`, 0...1.
        public let languageConfidence: Double
        /// The evidence was a coin flip. Set for a balanced Urdu/Hindi
        /// register call, and for a mean confidence that fell in the dead zone
        /// between the two acoustic bands.
        public let isAmbiguous: Bool
        /// This utterance disagrees with the committed language but has not
        /// yet been confirmed by a second one.
        public let isProvisional: Bool
        public let committedLanguage: TranscriptLanguage
        public let committedFamily: Family
        /// True on the utterance where the committed language actually moved.
        /// The verification harness times switch latency off this.
        public let didCommitSwitch: Bool
        /// Whether the text has to be re-transcribed by whisper to reach
        /// native script. Always true for Hindustani, because Apple cannot
        /// produce Nastaliq or Devanagari at all.
        public let needsWhisper: Bool
        /// Human-readable account of why, surfaced in the UI's inspector and
        /// in verification logs. Debugging a mis-route without this is
        /// guesswork.
        public let rationale: String
    }

    public var configuration: Configuration
    private let lexicon: RegisterLexicon

    // MARK: Hysteresis state

    private var committedFamily: Family = .english
    /// Sticky register, so a run of Hindustani utterances with no markers in
    /// them keeps whichever register the last decisive one established rather
    /// than snapping back to the default mid-conversation.
    private var committedRegister: TranscriptLanguage
    private var challenger: (family: Family, count: Int)?
    /// Acoustic challenger run: the family, how many windows have agreed, where
    /// the run started, and the voiced total at that point.
    private var acousticChallenger: (family: Family,
                                     votes: Int,
                                     startMediaTime: TimeInterval,
                                     voicedAtStart: TimeInterval)?
    /// Set by the user's manual override; pins the language and stops the
    /// router revising it.
    private var pinnedLanguage: TranscriptLanguage?

    public init(configuration: Configuration = Configuration(),
                lexicon: RegisterLexicon = .fallback) {
        self.configuration = configuration
        self.lexicon = lexicon
        self.committedRegister = configuration.scriptPreference.fallbackLanguage
    }

    public var committedLanguage: TranscriptLanguage {
        pinnedLanguage ?? (committedFamily == .english ? .english : committedRegister)
    }

    public mutating func reset() {
        committedFamily = .english
        committedRegister = configuration.scriptPreference.fallbackLanguage
        challenger = nil
        acousticChallenger = nil
        pinnedLanguage = nil
    }

    /// Pins the language by hand. Always available, never required — the point
    /// of the override is that a user who knows the meeting is in Urdu can say
    /// so, not that the router needs help.
    public mutating func pin(_ language: TranscriptLanguage?) {
        pinnedLanguage = language
        if let language {
            committedFamily = language == .english ? .english : .hindustani
            if language.isHindustani { committedRegister = language }
            challenger = nil
        }
    }

    public var pinned: TranscriptLanguage? { pinnedLanguage }

    /// Overrides the sticky register from outside.
    ///
    /// Exists because the best evidence about *register* arrives after this
    /// router has already made its call: Apple's romanization is mangled
    /// enough that marker words frequently do not survive it, whereas
    /// whisper's native-script output is clean. When a confirmatory decode
    /// settles the question, the answer is fed back here so the following
    /// utterances start in the right register instead of repeating the
    /// mistake.
    public mutating func setCommittedRegister(_ language: TranscriptLanguage) {
        guard language.isHindustani, pinnedLanguage == nil else { return }
        committedRegister = language
    }

    public var committedRegisterLanguage: TranscriptLanguage { committedRegister }

    // MARK: Acoustic routing

    /// Feeds one language-ID window and gets the committed state back.
    ///
    /// The hysteresis has two conditions and they guard against different
    /// things, which is why neither alone is enough:
    ///
    /// * `acousticVotesRequired` consecutive agreeing windows rejects the
    ///   isolated wrong window. On the calibration clip every window the model
    ///   got wrong at a 1.5 s length was a singleton.
    /// * `acousticMinimumVoicedSeconds` of voiced audio attributable to the
    ///   challenger rejects the stray word. Windows overlap by design, so a
    ///   vote count alone can be satisfied inside one word; a second of voiced
    ///   audio cannot be.
    ///
    /// Silence is excluded from the second condition rather than merely
    /// discounted. A challenger run that spans a pause has heard less of the new
    /// language than its wall-clock span suggests, and it is the amount heard
    /// that should decide.
    public mutating func observe(_ vote: AcousticVote) -> AcousticDecision {
        func decision(_ observed: Family,
                      didCommitSwitch: Bool,
                      isAbstention: Bool,
                      rationale: String) -> AcousticDecision {
            AcousticDecision(
                observedFamily: observed,
                committedFamily: committedFamily,
                committedLanguage: committedLanguage,
                didCommitSwitch: didCommitSwitch,
                isAbstention: isAbstention,
                challengerStartMediaTime: acousticChallenger?.startMediaTime,
                challengerVoicedSeconds: acousticChallenger
                    .map { vote.cumulativeVoicedSeconds - $0.voicedAtStart } ?? 0,
                challengerVotes: acousticChallenger?.votes ?? 0,
                rationale: rationale)
        }

        if let pinnedLanguage {
            return decision(pinnedLanguage == .english ? .english : .hindustani,
                            didCommitSwitch: false,
                            isAbstention: true,
                            rationale: "Language pinned to \(pinnedLanguage.displayName); "
                                     + "acoustic evidence ignored.")
        }

        let observed = vote.family
        // Abstention leaves the challenger run intact rather than breaking it.
        // A window the model was unsure about is an absence of evidence, and
        // treating it as evidence for the incumbent would make one uncertain
        // window in the middle of a switch reset the whole run.
        if vote.familyMass < configuration.acousticFamilyMassFloor {
            return decision(observed, didCommitSwitch: false, isAbstention: true,
                            rationale: String(format: "Abstained: only %.2f of the posterior was English or Hindustani (floor %.2f).",
                                              vote.familyMass, configuration.acousticFamilyMassFloor))
        }
        if vote.margin < configuration.acousticMargin {
            return decision(observed, didCommitSwitch: false, isAbstention: true,
                            rationale: String(format: "Abstained: p(en)=%.2f is inside the ±%.2f dead zone.",
                                              vote.englishProbability, configuration.acousticMargin))
        }
        // English has to clear a higher bar than Hindustani, because English is
        // what the model returns when it does not recognise the audio at all.
        if observed == .english, vote.englishMass < configuration.acousticEnglishMassFloor {
            return decision(observed, didCommitSwitch: false, isAbstention: true,
                            rationale: String(format: "Abstained: English took only %.2f of the whole posterior (floor %.2f), which is what unrecognised audio looks like.",
                                              vote.englishMass, configuration.acousticEnglishMassFloor))
        }

        if observed == committedFamily {
            acousticChallenger = nil
            return decision(observed, didCommitSwitch: false, isAbstention: false,
                            rationale: String(format: "p(en)=%.2f agrees with committed %@.",
                                              vote.englishProbability, committedFamily.rawValue))
        }

        // The run's start is the *start* of its first window, and the voiced
        // baseline is the voiced total at that same instant, so the two describe
        // the same moment and their difference is exactly the challenger's own
        // audio however much successive windows overlap.
        if acousticChallenger?.family != observed {
            acousticChallenger = (observed,
                                  votes: 0,
                                  startMediaTime: vote.windowStartMediaTime,
                                  voicedAtStart: vote.cumulativeVoicedSeconds - vote.voicedSeconds)
        }
        acousticChallenger?.votes += 1
        guard let run = acousticChallenger else {
            return decision(observed, didCommitSwitch: false, isAbstention: true,
                            rationale: "internal: challenger run vanished")
        }
        let voiced = vote.cumulativeVoicedSeconds - run.voicedAtStart

        let enoughVotes = run.votes >= configuration.acousticVotesRequired
        let enoughSpeech = voiced >= configuration.acousticMinimumVoicedSeconds - 1e-9
        if enoughVotes && enoughSpeech {
            committedFamily = observed
            // The confidence path's own challenger is stale the moment the
            // acoustic path commits, and leaving it set would let a later Apple
            // result complete a challenge that had already been overtaken.
            challenger = nil
            acousticChallenger = nil
            return AcousticDecision(
                observedFamily: observed,
                committedFamily: committedFamily,
                committedLanguage: committedLanguage,
                didCommitSwitch: true,
                isAbstention: false,
                challengerStartMediaTime: run.startMediaTime,
                challengerVoicedSeconds: voiced,
                challengerVotes: run.votes,
                rationale: String(format: "p(en)=%.2f: %d agreeing windows over %.2fs of voiced audio; committed switch to %@.",
                                  vote.englishProbability, run.votes, voiced, observed.rawValue))
        }

        return decision(observed, didCommitSwitch: false, isAbstention: false,
                        rationale: String(format: "p(en)=%.2f suggests %@: %d/%d windows, %.2f/%.2fs voiced; committed %@ unchanged.",
                                          vote.englishProbability, observed.rawValue,
                                          run.votes, configuration.acousticVotesRequired,
                                          voiced, configuration.acousticMinimumVoicedSeconds,
                                          committedFamily.rawValue))
    }

    /// Whether a window carries usable evidence, by the same rules `observe`
    /// applies.
    ///
    /// Exposed so that per-utterance tagging and the hysteresis cannot drift
    /// apart. They ask different questions of the same votes — "what language is
    /// this phrase" versus "should the committed language move" — and a vote the
    /// hysteresis ignores must not be one the tagger trusts.
    public func isInformative(_ vote: AcousticVote) -> Bool {
        guard vote.familyMass >= configuration.acousticFamilyMassFloor,
              vote.margin >= configuration.acousticMargin else { return false }
        if vote.family == .english, vote.englishMass < configuration.acousticEnglishMassFloor {
            return false
        }
        return true
    }

    /// Ends the current acoustic challenge without committing it.
    ///
    /// Called when speech stops. A challenger that was mid-run when the speaker
    /// fell silent has not been confirmed, and letting it resume against the
    /// next utterance minutes later would be treating two unrelated stretches
    /// of audio as one run.
    public mutating func endAcousticUtterance() {
        acousticChallenger = nil
    }

    // MARK: Classification

    /// Probability that this utterance was English, from mean confidence
    /// alone.
    ///
    /// A linear ramp between the two measured bands rather than a logistic
    /// curve: with only two calibration points a sigmoid's extra shape
    /// parameter would be invented, not measured.
    public func englishProbability(meanConfidence: Double) -> Double {
        let low = configuration.hindustaniCeiling
        let high = configuration.englishFloor
        guard high > low else { return meanConfidence >= high ? 1 : 0 }
        return min(1, max(0, (meanConfidence - low) / (high - low)))
    }

    /// Feeds one utterance and gets the routing decision, updating the
    /// hysteresis state.
    public mutating func classify(_ observation: Observation) -> Decision {
        if let pinnedLanguage {
            return Decision(utteranceID: observation.id,
                            language: pinnedLanguage,
                            languageConfidence: 1,
                            isAmbiguous: false,
                            isProvisional: false,
                            committedLanguage: pinnedLanguage,
                            committedFamily: pinnedLanguage == .english ? .english : .hindustani,
                            didCommitSwitch: false,
                            needsWhisper: pinnedLanguage.isHindustani,
                            rationale: "Language pinned to \(pinnedLanguage.displayName) by the user.")
        }

        let pEnglish = englishProbability(meanConfidence: observation.meanConfidence)
        let observed: Family = pEnglish >= 0.5 ? .english : .hindustani
        // Distance from the midpoint, doubled, so 0 is a coin flip and 1 is
        // the edge of a measured band.
        let acousticStrength = abs(pEnglish - 0.5) * 2
        let isDeadZone = acousticStrength < configuration.switchMargin

        // Too little audio or too few words to be evidence about anything.
        let isWeakEvidence = observation.duration < configuration.minimumEvidenceDuration
            || observation.tokenCount < configuration.minimumEvidenceTokens

        var didCommitSwitch = false
        var isProvisional = false
        var effectiveFamily = committedFamily
        var rationale: String

        if configuration.usesAcousticRouting {
            return confirmingDecision(observation,
                                      pEnglish: pEnglish,
                                      acousticStrength: acousticStrength,
                                      isWeakEvidence: isWeakEvidence)
        }

        if isWeakEvidence {
            challenger = nil
            effectiveFamily = committedFamily
            rationale = "Too short to judge (\(observation.tokenCount) token(s), "
                + String(format: "%.2fs", observation.duration)
                + "); kept committed \(committedFamily.rawValue)."
        } else if observed == committedFamily {
            challenger = nil
            effectiveFamily = committedFamily
            rationale = String(format: "Confidence %.2f agrees with committed %@ (p(en)=%.2f).",
                               observation.meanConfidence, committedFamily.rawValue, pEnglish)
        } else if isDeadZone {
            // Disagrees, but only just. Not enough to start a challenge, or
            // every borderline utterance would begin one.
            challenger = nil
            effectiveFamily = committedFamily
            isProvisional = true
            rationale = String(format: "Confidence %.2f leans %@ but is inside the ±%.2f dead zone; committed %@ unchanged.",
                               observation.meanConfidence, observed.rawValue,
                               configuration.switchMargin, committedFamily.rawValue)
        } else {
            let agreements = (challenger?.family == observed ? challenger!.count : 0) + 1
            if agreements >= configuration.agreementsRequired {
                committedFamily = observed
                challenger = nil
                effectiveFamily = observed
                didCommitSwitch = true
                rationale = String(format: "Confidence %.2f (p(en)=%.2f): %d consecutive utterances agree, committed switch to %@.",
                                   observation.meanConfidence, pEnglish,
                                   agreements, observed.rawValue)
            } else {
                challenger = (observed, agreements)
                // Route this utterance as what it sounds like even though the
                // committed language has not moved. Withholding the switch is
                // about stability, not about deliberately transcribing a word
                // in the wrong language.
                effectiveFamily = observed
                isProvisional = true
                rationale = String(format: "Confidence %.2f (p(en)=%.2f) suggests %@, but only %d of %d agreeing utterances; tagged provisionally, committed %@ unchanged.",
                                   observation.meanConfidence, pEnglish, observed.rawValue,
                                   agreements, configuration.agreementsRequired,
                                   committedFamily.rawValue)
            }
        }

        // MARK: Register

        var isAmbiguous = isDeadZone && !isWeakEvidence
        var languageConfidence = isWeakEvidence ? 0.5 : acousticStrength
        let language = resolveRegister(family: effectiveFamily,
                                      text: observation.text,
                                      mayUpdateCommitted: !isProvisional,
                                      isAmbiguous: &isAmbiguous,
                                      languageConfidence: &languageConfidence,
                                      rationale: &rationale)

        return Decision(utteranceID: observation.id,
                        language: language,
                        languageConfidence: min(1, max(0, languageConfidence)),
                        isAmbiguous: isAmbiguous,
                        isProvisional: isProvisional,
                        committedLanguage: committedLanguage,
                        committedFamily: committedFamily,
                        didCommitSwitch: didCommitSwitch,
                        needsWhisper: language.isHindustani,
                        rationale: rationale)
    }

    /// The Urdu-versus-Hindi call, shared by both evidence paths.
    ///
    /// Unchanged by the move to acoustic routing, and that is the point. The
    /// register question is lexical: Urdu and Hindi are the same spoken
    /// language, so no acoustic model can separate them, and one that appears to
    /// is reflecting its training data. Whisper's decode confidence was tested
    /// as a discriminator and rejected for exactly that — it preferred Hindi on
    /// every clip including genuinely Urdu ones.
    private mutating func resolveRegister(family: Family,
                                          text: String,
                                          mayUpdateCommitted: Bool,
                                          isAmbiguous: inout Bool,
                                          languageConfidence: inout Double,
                                          rationale: inout String) -> TranscriptLanguage {
        guard family == .hindustani else { return .english }

        let score = lexicon.score(text)
        if let indicated = score.indicatedLanguage,
           score.strength >= configuration.registerEvidenceThreshold {
            if mayUpdateCommitted { committedRegister = indicated }
            rationale += String(format: " Register: %d Urdu vs %d Hindi marker(s) → %@.",
                                score.urduMarkers, score.hindiMarkers, indicated.displayName)
            // The register call is only as good as its weakest input, and the
            // lexicon is the weaker of the two by a distance.
            languageConfidence = min(languageConfidence, 0.5 + 0.5 * score.strength)
            return indicated
        }

        isAmbiguous = true
        languageConfidence = min(languageConfidence, 0.5)
        if score.isSilent {
            rationale += " Register: no marker words, so it is genuinely"
                + " undecidable; kept \(committedRegister.displayName)"
                + " (\(score.sharedMarkers) shared-vocabulary token(s))."
        } else {
            rationale += String(format: " Register: %d Urdu vs %d Hindi marker(s) is too balanced to call; kept %@.",
                                score.urduMarkers, score.hindiMarkers,
                                committedRegister.displayName)
        }
        return committedRegister
    }

    /// The confidence path with acoustic routing live: it labels and confirms,
    /// it does not decide.
    ///
    /// Three outcomes, all of them recorded rather than collapsed, because a
    /// disagreement between two independent detectors is exactly the thing a
    /// user inspecting a wrong segment needs to be told about:
    ///
    /// * The two agree — certainty goes up, and the segment is no longer flagged.
    /// * They disagree — the acoustic call stands, because it is the better
    ///   measured of the two (100% of English windows and 99% overall on the
    ///   calibration clip, against a confidence signal with a dead zone wide
    ///   enough to need one), but certainty goes down and the segment is flagged
    ///   so the disagreement is visible.
    /// * Confidence has no opinion, which is the common case: it is missing
    ///   entirely on volatile results, and lands in the dead zone often enough
    ///   to matter on final ones.
    private mutating func confirmingDecision(_ observation: Observation,
                                             pEnglish: Double,
                                             acousticStrength: Double,
                                             isWeakEvidence: Bool) -> Decision {
        let family = observation.acousticFamily ?? committedFamily
        let confidenceHasOpinion = !isWeakEvidence
            && acousticStrength >= configuration.switchMargin
        let confidenceFamily: Family? = confidenceHasOpinion
            ? (pEnglish >= 0.5 ? .english : .hindustani)
            : nil

        let base = max(0, min(1, observation.acousticConfidence))
        var isAmbiguous = false
        var languageConfidence: Double
        var rationale: String

        switch confidenceFamily {
        case .some(let confirmed) where confirmed == family:
            languageConfidence = min(1, (1 + max(base, acousticStrength)) / 2)
            rationale = String(format: "Language ID heard %@ (margin %.2f); Apple's confidence %.2f agrees.",
                               family.rawValue, base, observation.meanConfidence)
        case .some(let contradicting):
            languageConfidence = base * (1 - acousticStrength)
            isAmbiguous = true
            rationale = String(format: "Language ID heard %@ (margin %.2f) but Apple's confidence %.2f reads %@; kept the acoustic call and flagged it.",
                               family.rawValue, base, observation.meanConfidence,
                               contradicting.rawValue)
        case .none:
            languageConfidence = base
            isAmbiguous = observation.acousticFamily == nil
            rationale = observation.acousticFamily == nil
                ? String(format: "No acoustic window covered %.2f-%.2fs; tagged with committed %@.",
                         observation.startMediaTime, observation.endMediaTime, family.rawValue)
                : String(format: "Language ID heard %@ (margin %.2f); Apple's confidence %@ had no opinion.",
                         family.rawValue, base,
                         isWeakEvidence ? "was absent or too short to use" : "landed in the dead zone")
        }

        let language = resolveRegister(family: family,
                                       text: observation.text,
                                       mayUpdateCommitted: family == committedFamily,
                                       isAmbiguous: &isAmbiguous,
                                       languageConfidence: &languageConfidence,
                                       rationale: &rationale)

        return Decision(utteranceID: observation.id,
                        language: language,
                        languageConfidence: min(1, max(0, languageConfidence)),
                        isAmbiguous: isAmbiguous,
                        // Never provisional on this path: provisionality
                        // described a challenge in progress, and challenges now
                        // live entirely in `observe`.
                        isProvisional: false,
                        committedLanguage: committedLanguage,
                        committedFamily: committedFamily,
                        didCommitSwitch: false,
                        needsWhisper: language.isHindustani,
                        rationale: rationale)
    }
}
