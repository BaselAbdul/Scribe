import Foundation
import Testing
@testable import ScribeCore

/// The acoustic hysteresis, tested without audio.
///
/// This is the part of the change most likely to be wrong in a way that only
/// shows up in a real meeting, and it is also the part that replaced a rule with
/// a decade of intuition behind it — "two utterances" — with one that trades
/// some of that stability for three and a half seconds of latency. So the trade
/// is pinned down here rather than left to the end-to-end run: what commits, what
/// does not, and specifically which stray-word cases the new rule still catches
/// and which one it provably does not.
///
/// The probabilities used are the ones actually measured from `tiny` on the
/// code-switched clip: English windows come back at p(en) 0.99–1.00 with 0.93–1.00
/// of the whole posterior on English, and Hindustani windows at p(en) 0.00–0.09.
@Suite("AcousticLanguageRouting")
struct AcousticRouterTests {

    private func makeRouter(votes: Int = 2,
                            voiced: TimeInterval = 1.05,
                            preference: ScriptPreference = .urduNastaliq) -> LanguageRouter {
        var configuration = LanguageRouter.Configuration()
        configuration.usesAcousticRouting = true
        configuration.acousticVotesRequired = votes
        configuration.acousticMinimumVoicedSeconds = voiced
        configuration.scriptPreference = preference
        return LanguageRouter(configuration: configuration, lexicon: .fallback)
    }

    /// Builds a vote as the windower would, with the window fully voiced.
    ///
    /// `cumulativeVoiced` defaults to the window's end, which is what a
    /// continuously-speaking talker produces and therefore the case most of these
    /// tests want.
    private func vote(english: Double,
                      endingAt end: TimeInterval,
                      window: TimeInterval = 1.5,
                      voicedInWindow: TimeInterval? = nil,
                      cumulativeVoiced: TimeInterval? = nil,
                      familyMass: Double = 0.97,
                      englishMass: Double? = nil) -> LanguageRouter.AcousticVote {
        let voiced = voicedInWindow ?? window
        return LanguageRouter.AcousticVote(
            windowStartMediaTime: end - window,
            windowEndMediaTime: end,
            englishProbability: english,
            familyMass: familyMass,
            englishMass: englishMass ?? (english >= 0.5 ? familyMass : 0.02),
            voicedSeconds: voiced,
            cumulativeVoicedSeconds: cumulativeVoiced ?? end)
    }

    private static let hindustani = 0.03
    private static let english = 0.99

    // MARK: Committing

    @Test func startsCommittedToEnglishAndStaysThereOnAgreeingWindows() {
        var router = makeRouter()
        let decision = router.observe(vote(english: Self.english, endingAt: 1.5))
        #expect(decision.didCommitSwitch == false)
        #expect(decision.isAbstention == false)
        #expect(router.committedLanguage == .english)
    }

    @Test func oneHindustaniWindowDoesNotCommit() {
        var router = makeRouter()
        let decision = router.observe(vote(english: Self.hindustani, endingAt: 1.5))
        #expect(decision.didCommitSwitch == false)
        #expect(decision.challengerVotes == 1)
        #expect(router.committedLanguage == .english)
    }

    @Test func twoAgreeingWindowsWithEnoughSpeechCommit() {
        var router = makeRouter()
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.5))
        let second = router.observe(vote(english: Self.hindustani, endingAt: 1.65))

        #expect(second.didCommitSwitch)
        #expect(router.committedLanguage.isHindustani)
        // The run is measured from the first agreeing window's *start*, so the
        // reported speech is the challenger's own audio and not just the hop.
        #expect(second.challengerVoicedSeconds >= 1.05)
    }

    /// The headline latency claim, expressed as a property rather than a
    /// measurement: two windows at a 0.15 s hop cost 0.15 s beyond the first
    /// window, not a further whole window.
    @Test func commitCostsOneHopBeyondTheFirstAgreeingWindow() {
        var router = makeRouter()
        let first = vote(english: Self.hindustani, endingAt: 9.15, window: 1.15)
        _ = router.observe(first)
        let second = router.observe(vote(english: Self.hindustani, endingAt: 9.30, window: 1.30))

        #expect(second.didCommitSwitch)
        #expect(second.challengerStartMediaTime == first.windowStartMediaTime)
        #expect(9.30 - first.windowStartMediaTime <= 1.45)
    }

    @Test func switchingBackToEnglishUsesTheSameRule() {
        var router = makeRouter()
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.5))
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.65))
        #expect(router.committedLanguage.isHindustani)

        let first = router.observe(vote(english: Self.english, endingAt: 5.0))
        #expect(first.didCommitSwitch == false)
        let second = router.observe(vote(english: Self.english, endingAt: 5.15))
        #expect(second.didCommitSwitch)
        #expect(router.committedLanguage == .english)
    }

    // MARK: Stability

    /// The stray-word guarantee, in the form the new rule actually provides it.
    ///
    /// A 0.74 s word — the length of the one in the stray-word clip — cannot
    /// satisfy a 1.05 s voiced requirement no matter how many overlapping windows
    /// vote for it, because the requirement is about audio heard rather than
    /// windows counted.
    @Test func aShortStrayWordCannotCommitHoweverManyWindowsSeeIt() {
        var router = makeRouter()
        _ = router.observe(vote(english: Self.english, endingAt: 3.0))

        // Four overlapping windows all leaning Hindustani, but the voiced total
        // behind them never exceeds the 0.74 s the word lasted.
        for step in 0..<4 {
            let end = 3.9 + Double(step) * 0.15
            let decision = router.observe(vote(english: Self.hindustani,
                                               endingAt: end,
                                               voicedInWindow: 0.74,
                                               cumulativeVoiced: 3.0 + 0.74))
            #expect(decision.didCommitSwitch == false)
        }
        #expect(router.committedLanguage == .english)
    }

    /// The limit of that guarantee, asserted rather than glossed over.
    ///
    /// The rule is "at least 1.05 s of voiced challenger audio", not "at least
    /// two utterances", so a single word drawn out past 1.05 s *will* commit. This
    /// is the price of the latency and it should fail loudly if someone later
    /// changes the threshold expecting the old behaviour.
    @Test func aWordHeldLongerThanTheVoicedFloorDoesCommit() {
        var router = makeRouter()
        _ = router.observe(vote(english: Self.english, endingAt: 3.0))
        _ = router.observe(vote(english: Self.hindustani, endingAt: 4.2,
                                voicedInWindow: 1.2, cumulativeVoiced: 4.2))
        let second = router.observe(vote(english: Self.hindustani, endingAt: 4.35,
                                         voicedInWindow: 1.35, cumulativeVoiced: 4.35))
        #expect(second.didCommitSwitch)
    }

    @Test func nonConsecutiveChallengersDoNotAccumulate() {
        var router = makeRouter()
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.5))
        _ = router.observe(vote(english: Self.english, endingAt: 3.0))
        let third = router.observe(vote(english: Self.hindustani, endingAt: 5.0))

        #expect(third.didCommitSwitch == false)
        #expect(third.challengerVotes == 1)
        #expect(router.committedLanguage == .english)
    }

    /// A pause resets the run. Two stretches of speech either side of a silence
    /// are not one body of evidence, and without this a challenger could
    /// accumulate across an arbitrarily long gap.
    @Test func endingAnUtteranceDiscardsAnUncommittedChallenge() {
        var router = makeRouter()
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.5))
        router.endAcousticUtterance()
        let next = router.observe(vote(english: Self.hindustani, endingAt: 8.0))

        #expect(next.didCommitSwitch == false)
        #expect(next.challengerVotes == 1)
    }

    // MARK: Abstention

    @Test func aWindowInsideTheDeadZoneIsNotEvidenceEitherWay() {
        var router = makeRouter()
        let decision = router.observe(vote(english: 0.6, endingAt: 1.5))
        #expect(decision.isAbstention)
        #expect(decision.challengerVotes == 0)
    }

    @Test func aWindowWhoseMassMissedBothFamiliesAbstains() {
        var router = makeRouter()
        // What silence and cross-talk look like: almost none of the posterior
        // landed on English or Hindustani.
        let decision = router.observe(vote(english: Self.hindustani, endingAt: 1.5,
                                           familyMass: 0.04))
        #expect(decision.isAbstention)
    }

    /// Whisper answers "English" for audio it cannot place, so an English vote
    /// has to clear a higher absolute bar than a Hindustani one. Without this a
    /// tone or a burst of noise dropped a committed Urdu session back to English.
    @Test func unrecognisedAudioCannotFlipACommittedHindustaniSession() {
        var router = makeRouter()
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.5))
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.65))
        #expect(router.committedLanguage.isHindustani)

        // Measured from a 440 Hz tone: en=0.38 with the remainder scattered over
        // Korean, Chinese and Japanese, which renormalises to a confident-looking
        // 0.94 for English.
        for step in 0..<6 {
            let decision = router.observe(vote(english: 0.94,
                                               endingAt: 3.0 + Double(step) * 0.15,
                                               familyMass: 0.40,
                                               englishMass: 0.38))
            #expect(decision.isAbstention)
        }
        #expect(router.committedLanguage.isHindustani)
    }

    @Test func genuineEnglishClearsTheHigherBar() {
        var router = makeRouter()
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.5))
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.65))

        // The lowest absolute English mass measured on any English window of the
        // calibration clip was 0.93.
        _ = router.observe(vote(english: 0.99, endingAt: 5.0,
                                familyMass: 0.93, englishMass: 0.93))
        let second = router.observe(vote(english: 0.99, endingAt: 5.15,
                                         familyMass: 0.93, englishMass: 0.93))
        #expect(second.didCommitSwitch)
    }

    /// An abstention is an absence of evidence, not evidence for the incumbent.
    /// Breaking the run on one uncertain window in the middle of a switch would
    /// cost a full extra window for no gain.
    @Test func anAbstentionInTheMiddleOfARunDoesNotBreakIt() {
        var router = makeRouter(votes: 2)
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.5))
        let abstained = router.observe(vote(english: Self.hindustani, endingAt: 1.65,
                                           familyMass: 0.05))
        #expect(abstained.isAbstention)
        #expect(abstained.challengerVotes == 1)

        let third = router.observe(vote(english: Self.hindustani, endingAt: 1.8))
        #expect(third.didCommitSwitch)
    }

    // MARK: Pinning and register

    @Test func pinningIgnoresAcousticEvidenceEntirely() {
        var router = makeRouter()
        router.pin(.urdu)
        for step in 0..<6 {
            let decision = router.observe(vote(english: Self.english,
                                               endingAt: 1.5 + Double(step) * 0.15))
            #expect(decision.didCommitSwitch == false)
        }
        #expect(router.committedLanguage == .urdu)
    }

    @Test func resetClearsAnInFlightAcousticChallenge() {
        var router = makeRouter()
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.5))
        router.reset()
        let next = router.observe(vote(english: Self.hindustani, endingAt: 1.65))
        #expect(next.didCommitSwitch == false)
        #expect(router.committedLanguage == .english)
    }

    /// Acoustic routing must not touch the Urdu-versus-Hindi call. The two are
    /// the same spoken language, so no acoustic model can separate them, and one
    /// that appears to is reporting its training-data balance.
    @Test func acousticEvidenceNeverDecidesRegister() {
        var router = makeRouter(preference: .urduNastaliq)
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.5))
        _ = router.observe(vote(english: Self.hindustani, endingAt: 1.65))
        // Committed to Hindustani on acoustics alone: the register is the
        // preference, untouched, and no amount of further acoustic evidence
        // moves it.
        #expect(router.committedLanguage == .urdu)
        for step in 0..<8 {
            _ = router.observe(vote(english: Self.hindustani,
                                    endingAt: 2.0 + Double(step) * 0.15))
        }
        #expect(router.committedRegisterLanguage == .urdu)

        // Only the lexicon moves it, and it does so through the text path.
        let decision = router.classify(LanguageRouter.Observation(
            meanConfidence: 0.3, tokenCount: 8,
            text: "ye pustak bahut rochak hai mera vichar prashn",
            startMediaTime: 2.0, endMediaTime: 4.0,
            acousticFamily: .hindustani, acousticConfidence: 0.94))
        #expect(decision.language == .hindi)
    }

    // MARK: Confidence as confirmation

    @Test func confidenceAgreeingWithLanguageIDRaisesCertainty() {
        var router = makeRouter()
        let decision = router.classify(LanguageRouter.Observation(
            meanConfidence: 0.95, tokenCount: 6, text: "this is clearly english",
            startMediaTime: 0, endMediaTime: 2,
            acousticFamily: .english, acousticConfidence: 0.94))

        #expect(decision.language == .english)
        #expect(decision.isAmbiguous == false)
        #expect(decision.languageConfidence > 0.94)
        #expect(decision.rationale.contains("agrees"))
    }

    /// When the two detectors disagree the acoustic call stands, because it is
    /// the better measured of the two, but the segment is flagged so the
    /// disagreement is visible rather than averaged away.
    @Test func confidenceContradictingLanguageIDFlagsTheSegment() {
        var router = makeRouter()
        let decision = router.classify(LanguageRouter.Observation(
            meanConfidence: 0.95, tokenCount: 6, text: "mujhe aap se baat karni hai",
            startMediaTime: 0, endMediaTime: 2,
            acousticFamily: .hindustani, acousticConfidence: 0.94))

        #expect(decision.language.isHindustani)
        #expect(decision.isAmbiguous)
        #expect(decision.needsWhisper)
    }

    /// The common case, and the reason for the whole change: confidence is absent
    /// on volatile results and lands in the dead zone often enough to matter on
    /// final ones. Language ID alone has to be sufficient.
    ///
    /// Note what `languageConfidence` is about. It describes certainty in the
    /// *final* answer, which is a register — and Apple's romanization of this
    /// utterance carries no marker word, so the register really is a coin flip
    /// even though the family is not. 0.5 with the ambiguity flag set is the
    /// honest report, and the family call is still confident enough to route the
    /// audio to whisper, which is what actually has to happen.
    @Test func aMissingConfidenceStillRoutesToWhisper() {
        var router = makeRouter()
        let decision = router.classify(LanguageRouter.Observation(
            meanConfidence: 0, tokenCount: 0, text: "Mavkiki, Muchi, Abse",
            startMediaTime: 0, endMediaTime: 2,
            acousticFamily: .hindustani, acousticConfidence: 0.97))

        #expect(decision.language.isHindustani)
        #expect(decision.needsWhisper)
        #expect(decision.isAmbiguous)
        #expect(decision.rationale.contains("Language ID heard hindustani"))
    }

    /// The same utterance with a marker word in it: now the register is decided
    /// too, and the confidence reflects both signals rather than being clamped by
    /// the weaker one.
    @Test func languageIDPlusAMarkerWordYieldsAConfidentRegister() {
        var router = makeRouter()
        let decision = router.classify(LanguageRouter.Observation(
            meanConfidence: 0, tokenCount: 8,
            text: "mujhe ek zaroori muamla par faisla karna hai",
            startMediaTime: 0, endMediaTime: 2,
            acousticFamily: .hindustani, acousticConfidence: 0.97))

        #expect(decision.language == .urdu)
        #expect(decision.isAmbiguous == false)
        #expect(decision.languageConfidence > 0.9)
    }

    /// The confidence path must never move the committed language while acoustic
    /// routing is live, or the two would race and the slower one would sometimes
    /// win.
    @Test func confidenceCannotCommitASwitchWhileLanguageIDIsRunning() {
        var router = makeRouter()
        for start in stride(from: 0.0, to: 12.0, by: 3.0) {
            let decision = router.classify(LanguageRouter.Observation(
                meanConfidence: 0.28, tokenCount: 6,
                text: "mujhe ek zaroori baat karni hai",
                startMediaTime: start, endMediaTime: start + 2.5,
                acousticFamily: nil, acousticConfidence: 0))
            #expect(decision.didCommitSwitch == false)
            #expect(decision.isProvisional == false)
        }
        #expect(router.committedLanguage == .english)
    }

    /// And with no model installed it must go back to being the trigger, so a
    /// missing 74 MB download degrades to the previous behaviour rather than to
    /// no language switching at all.
    @Test func withoutLanguageIDTheConfidencePathStillCommits() {
        var configuration = LanguageRouter.Configuration()
        configuration.usesAcousticRouting = false
        var router = LanguageRouter(configuration: configuration, lexicon: .fallback)

        _ = router.classify(LanguageRouter.Observation(
            meanConfidence: 0.28, tokenCount: 6, text: "mujhe ek zaroori baat karni hai",
            startMediaTime: 0, endMediaTime: 2.5))
        let second = router.classify(LanguageRouter.Observation(
            meanConfidence: 0.28, tokenCount: 6, text: "mujhe ek zaroori baat karni hai",
            startMediaTime: 3, endMediaTime: 5.5))

        #expect(second.didCommitSwitch)
        #expect(router.committedLanguage.isHindustani)
    }
}
