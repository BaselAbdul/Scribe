import Foundation
import Testing
@testable import ScribeCore

/// The hysteresis is the part of this milestone most likely to be subtly wrong
/// in a way that only shows up in a real meeting, so it is tested exhaustively
/// here without recording anything.
///
/// The confidence values used are the ones actually measured on this machine:
/// English tokens come back at 0.83–0.999 through the `en_US` model and
/// Hindustani at 0.042–0.58.
@Suite("LanguageRouter")
struct LanguageRouterTests {

    private static let englishConfidence = 0.93
    private static let hindustaniConfidence = 0.28

    private func makeRouter(agreements: Int = 2,
                            preference: ScriptPreference = .urduNastaliq) -> LanguageRouter {
        var configuration = LanguageRouter.Configuration()
        configuration.agreementsRequired = agreements
        configuration.scriptPreference = preference
        return LanguageRouter(configuration: configuration, lexicon: .fallback)
    }

    private func observation(_ confidence: Double,
                             text: String = "one two three four five",
                             at start: TimeInterval = 0,
                             duration: TimeInterval = 2.5) -> LanguageRouter.Observation {
        LanguageRouter.Observation(
            meanConfidence: confidence,
            tokenCount: text.split(separator: " ").count,
            text: text,
            startMediaTime: start,
            endMediaTime: start + duration)
    }

    // MARK: Acoustic classification

    @Test func measuredConfidenceBandsClassifyCorrectly() {
        let router = makeRouter()
        // The two observed bands must land on opposite sides, with room to
        // spare, or the whole detector is miscalibrated.
        #expect(router.englishProbability(meanConfidence: 0.999) == 1)
        #expect(router.englishProbability(meanConfidence: 0.83) > 0.9)
        #expect(router.englishProbability(meanConfidence: 0.58) < 0.1)
        #expect(router.englishProbability(meanConfidence: 0.042) == 0)
    }

    @Test func startsCommittedToEnglish() {
        let router = makeRouter()
        #expect(router.committedLanguage == .english)
    }

    // MARK: Hysteresis

    @Test func oneHindustaniUtteranceDoesNotCommitASwitch() {
        var router = makeRouter()
        let decision = router.classify(observation(Self.hindustaniConfidence))

        #expect(decision.didCommitSwitch == false)
        #expect(decision.isProvisional)
        #expect(router.committedLanguage == .english)
        // Still routed as what it sounds like: withholding the *switch* is
        // about stability, not about deliberately transcribing in the wrong
        // language.
        #expect(decision.language.isHindustani)
        #expect(decision.needsWhisper)
    }

    @Test func twoAgreeingUtterancesCommitTheSwitch() {
        var router = makeRouter()
        _ = router.classify(observation(Self.hindustaniConfidence, at: 0))
        let second = router.classify(observation(Self.hindustaniConfidence, at: 3))

        #expect(second.didCommitSwitch)
        #expect(second.isProvisional == false)
        #expect(router.committedLanguage.isHindustani)
    }

    /// The headline stability requirement: a single stray foreign word between
    /// two runs of the incumbent language must leave the committed state alone.
    @Test func strayWordBetweenIncumbentUtterancesNeverCommits() {
        var router = makeRouter()
        _ = router.classify(observation(Self.englishConfidence, at: 0))
        let stray = router.classify(observation(Self.hindustaniConfidence,
                                                text: "zaroori", at: 3, duration: 0.7))
        let back = router.classify(observation(Self.englishConfidence, at: 4))

        #expect(stray.didCommitSwitch == false)
        #expect(back.didCommitSwitch == false)
        #expect(router.committedLanguage == .english)
    }

    /// Two non-consecutive challengers must not accumulate into a switch:
    /// the count has to reset when the incumbent reasserts itself.
    @Test func nonConsecutiveChallengersDoNotAccumulate() {
        var router = makeRouter()
        _ = router.classify(observation(Self.hindustaniConfidence, at: 0))
        _ = router.classify(observation(Self.englishConfidence, at: 3))
        let third = router.classify(observation(Self.hindustaniConfidence, at: 6))

        #expect(third.didCommitSwitch == false)
        #expect(router.committedLanguage == .english)
    }

    @Test func switchingBackToEnglishAlsoNeedsTwoUtterances() {
        var router = makeRouter()
        _ = router.classify(observation(Self.hindustaniConfidence, at: 0))
        _ = router.classify(observation(Self.hindustaniConfidence, at: 3))
        #expect(router.committedLanguage.isHindustani)

        let first = router.classify(observation(Self.englishConfidence, at: 6))
        #expect(first.didCommitSwitch == false)
        #expect(router.committedLanguage.isHindustani)

        let second = router.classify(observation(Self.englishConfidence, at: 9))
        #expect(second.didCommitSwitch)
        #expect(router.committedLanguage == .english)
    }

    @Test func agreementRequirementIsConfigurable() {
        var router = makeRouter(agreements: 3)
        _ = router.classify(observation(Self.hindustaniConfidence, at: 0))
        _ = router.classify(observation(Self.hindustaniConfidence, at: 3))
        #expect(router.committedLanguage == .english)
        let third = router.classify(observation(Self.hindustaniConfidence, at: 6))
        #expect(third.didCommitSwitch)
    }

    // MARK: Dead zone and weak evidence

    @Test func confidenceInTheDeadZoneDoesNotStartAChallenge() {
        var router = makeRouter()
        // Midway between the two measured bands: leans Hindustani but not
        // enough to act on.
        let midpoint = (0.60 + 0.84) / 2
        let first = router.classify(observation(midpoint, at: 0))
        let second = router.classify(observation(midpoint, at: 3))

        #expect(first.didCommitSwitch == false)
        #expect(second.didCommitSwitch == false)
        #expect(first.isAmbiguous)
        #expect(router.committedLanguage == .english)
    }

    @Test func veryShortUtterancesAreExcludedFromTheHysteresis() {
        var router = makeRouter()
        // Two consecutive Hindustani-sounding utterances that are each a
        // single short word. Without the weak-evidence guard these would
        // commit a switch on almost no information.
        _ = router.classify(observation(Self.hindustaniConfidence,
                                        text: "acha", at: 0, duration: 0.2))
        let second = router.classify(observation(Self.hindustaniConfidence,
                                                 text: "theek", at: 1, duration: 0.2))
        #expect(second.didCommitSwitch == false)
        #expect(router.committedLanguage == .english)
    }

    // MARK: Register

    @Test func perseoArabicVocabularySelectsUrdu() {
        var router = makeRouter()
        let text = "mujhe aapse ek zaroori baat karni hai is muamla par"
        _ = router.classify(observation(Self.hindustaniConfidence, text: text, at: 0))
        let decision = router.classify(observation(Self.hindustaniConfidence, text: text, at: 3))

        #expect(decision.language == .urdu)
        #expect(decision.isAmbiguous == false)
    }

    @Test func sanskriticVocabularySelectsHindi() {
        var router = makeRouter()
        let text = "ye pustak bahut rochak hai mera vichar prashn"
        _ = router.classify(observation(Self.hindustaniConfidence, text: text, at: 0))
        let decision = router.classify(observation(Self.hindustaniConfidence, text: text, at: 3))

        #expect(decision.language == .hindi)
        #expect(decision.isAmbiguous == false)
    }

    /// The honesty requirement. Shared-vocabulary-only Hindustani is genuinely
    /// both languages, and the router has to say so rather than presenting the
    /// default as a finding.
    @Test func sharedVocabularyIsFlaggedAmbiguousAndDefaultsToUrdu() {
        var router = makeRouter()
        let text = "mujhe aap se baat karni hai kal subah"
        _ = router.classify(observation(Self.hindustaniConfidence, text: text, at: 0))
        let decision = router.classify(observation(Self.hindustaniConfidence, text: text, at: 3))

        #expect(decision.language == .urdu)
        #expect(decision.isAmbiguous)
        #expect(decision.languageConfidence <= 0.5)
    }

    @Test func scriptPreferenceChangesTheAmbiguousDefault() {
        var router = makeRouter(preference: .devanagari)
        let text = "mujhe aap se baat karni hai kal subah"
        _ = router.classify(observation(Self.hindustaniConfidence, text: text, at: 0))
        let decision = router.classify(observation(Self.hindustaniConfidence, text: text, at: 3))

        #expect(decision.language == .hindi)
        #expect(decision.isAmbiguous)
    }

    /// A run of marker-free Hindustani should keep whichever register the last
    /// decisive utterance established, rather than snapping back to the
    /// default halfway through someone speaking.
    @Test func registerIsStickyAcrossMarkerFreeUtterances() {
        var router = makeRouter(preference: .urduNastaliq)
        let hindiText = "ye pustak bahut rochak hai mera vichar prashn"
        _ = router.classify(observation(Self.hindustaniConfidence, text: hindiText, at: 0))
        _ = router.classify(observation(Self.hindustaniConfidence, text: hindiText, at: 3))

        let neutral = router.classify(observation(Self.hindustaniConfidence,
                                                  text: "mujhe aap se baat karni hai",
                                                  at: 6))
        #expect(neutral.language == .hindi)
        #expect(neutral.isAmbiguous)
    }

    @Test func balancedMarkersAreReportedAsAmbiguous() {
        var router = makeRouter()
        // One marker from each register cancels out.
        let text = "zaroori pustak hai"
        _ = router.classify(observation(Self.hindustaniConfidence, text: text, at: 0))
        let decision = router.classify(observation(Self.hindustaniConfidence, text: text, at: 3))
        #expect(decision.isAmbiguous)
    }

    // MARK: Manual override

    @Test func pinningOverridesEverySubsequentDecision() {
        var router = makeRouter()
        router.pin(.urdu)

        let decision = router.classify(observation(Self.englishConfidence,
                                                   text: "this is clearly english"))
        #expect(decision.language == .urdu)
        #expect(decision.languageConfidence == 1)
        #expect(decision.isAmbiguous == false)
        #expect(router.committedLanguage == .urdu)
    }

    @Test func unpinningRestoresAutomaticRouting() {
        var router = makeRouter()
        router.pin(.urdu)
        router.pin(nil)

        _ = router.classify(observation(Self.englishConfidence, at: 0))
        let decision = router.classify(observation(Self.englishConfidence, at: 3))
        #expect(decision.language == .english)
        #expect(router.pinned == nil)
    }

    @Test func resetReturnsToTheInitialState() {
        var router = makeRouter()
        _ = router.classify(observation(Self.hindustaniConfidence, at: 0))
        _ = router.classify(observation(Self.hindustaniConfidence, at: 3))
        router.reset()
        #expect(router.committedLanguage == .english)
        #expect(router.pinned == nil)
    }

    // MARK: Whisper routing

    @Test func onlyHindustaniIsRoutedToWhisper() {
        var router = makeRouter()
        let english = router.classify(observation(Self.englishConfidence))
        #expect(english.needsWhisper == false)

        _ = router.classify(observation(Self.hindustaniConfidence, at: 3))
        let hindustani = router.classify(observation(Self.hindustaniConfidence, at: 6))
        #expect(hindustani.needsWhisper)
    }

    @Test func everyDecisionCarriesAReadableRationale() {
        var router = makeRouter()
        let decision = router.classify(observation(Self.hindustaniConfidence,
                                                   text: "zaroori baat"))
        #expect(!decision.rationale.isEmpty)
        // Debugging a mis-route without the numbers in it would be guesswork.
        #expect(decision.rationale.contains("0.28"))
    }
}

@Suite("RegisterLexicon")
struct RegisterLexiconTests {

    @Test func scoresPersianAndSanskritMarkersSeparately() {
        let lexicon = RegisterLexicon.fallback
        let urdu = lexicon.score("mujhe ek zaroori muamla par faisla karna hai")
        #expect(urdu.urduMarkers >= 2)
        #expect(urdu.hindiMarkers == 0)
        #expect(urdu.indicatedLanguage == .urdu)

        let hindi = lexicon.score("mera vichar hai ki ye pustak rochak hai")
        #expect(hindi.hindiMarkers >= 2)
        #expect(hindi.urduMarkers == 0)
        #expect(hindi.indicatedLanguage == .hindi)
    }

    @Test func sharedVocabularyProducesNoSignal() {
        let lexicon = RegisterLexicon.fallback
        let score = lexicon.score("mujhe aap se baat karni hai")
        #expect(score.isSilent)
        #expect(score.indicatedLanguage == nil)
        #expect(score.sharedMarkers > 0)
        #expect(score.strength == 0)
    }

    @Test func diacriticsAndCaseAreFoldedAway() {
        // Romanized Hindustani has no settled orthography, so a fixed word
        // list is only useful if it matches through case and accents.
        let lexicon = RegisterLexicon.fallback
        #expect(lexicon.score("ZAROORI").urduMarkers == 1)
        #expect(lexicon.score("zarūrī").urduMarkers == 1)
    }

    @Test func nativeScriptFormsAlsoScore() {
        let lexicon = RegisterLexicon.fallback
        #expect(lexicon.score("مجھے ایک ضروری بات").urduMarkers >= 1)
        #expect(lexicon.score("यह पुस्तक रोचक है").hindiMarkers >= 1)
    }

    @Test func aTokenClaimedByBothRegistersIsTreatedAsNeutral() {
        // Otherwise the classifier's answer would depend on set iteration
        // order, which is not a defensible way to pick a script.
        let lexicon = RegisterLexicon(urdu: ["contested", "urduonly"],
                                      hindi: ["contested", "hindionly"],
                                      shared: [])
        let score = lexicon.score("contested")
        #expect(score.isSilent)
        #expect(score.sharedMarkers == 1)
    }

    @Test func shippedLexiconLoadsAndIsSubstantial() throws {
        // Guards against the JSON drifting out of the shape the decoder wants,
        // which would silently fall back to the much smaller built-in list.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // ScribeCoreTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
        let url = repoRoot.appendingPathComponent("Resources/register-lexicon.json")
        let lexicon = try RegisterLexicon.load(from: url)
        #expect(lexicon.urduTokenCount > 200)
        #expect(lexicon.hindiTokenCount > 200)
        #expect(lexicon.sharedTokenCount > 50)

        // And it must still make the right calls on the sentences the app was
        // actually observed producing.
        #expect(lexicon.score("mujhe Aapse ek zaroori baat Karni Hai")
            .indicatedLanguage == .urdu)
        #expect(lexicon.score("ye pustak bahut rochak hai aur mujhe aisi parna acha Laga")
            .indicatedLanguage == .hindi)
    }
}
