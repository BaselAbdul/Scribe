import Foundation
import Testing
@testable import ScribeAudio
@testable import ScribeCore

/// Which recordings automatic stopping is allowed to end.
///
/// This is the half of the feature that was broken, and it was broken in a way
/// no test would have caught: the rule was correct, it simply excluded almost
/// every recording anyone makes. Eligibility used to mean "Scribe started this
/// recording itself", so pressing Record when a call began — the ordinary way
/// to use the app — opted you out of the feature silently. It now means a
/// watched conferencing app was genuinely on the microphone while the recording
/// ran, whoever pressed the button.
@Suite("Automatic stop eligibility")
struct MeetingAutoStopEligibilityTests {

    @MainActor
    private func makeSettings() -> Settings {
        Settings(defaults: UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe-test-\(UUID().uuidString)")!)
    }

    private let zoom = MeetingApp(bundleIdentifier: "us.zoom.xos", name: "Zoom")

    /// Nothing was ever seen on the microphone, so there is no meeting to have
    /// ended. This is the case that must stay excluded: a voice memo is not
    /// something to end on somebody's behalf.
    @Test @MainActor func aRecordingWithNoMeetingAppIsNotEligible() {
        let engine = RecordingEngine(settings: makeSettings())
        #expect(engine.meetingBeingRecorded == nil)
        #expect(!engine.isAutoStopEligible)
    }

    /// The case the user hit. Six of eight of their recordings were started by
    /// hand during a call, and every one of them was excluded.
    @Test @MainActor func aRecordingWithAnAdoptedMeetingAppIsEligible() {
        let engine = RecordingEngine(settings: makeSettings())
        engine.meetingBeingRecorded = zoom
        #expect(engine.isAutoStopEligible)
    }

    /// Adoption is not the only route: a recording Scribe started for a
    /// detected meeting stays eligible, which is what it already did.
    @Test @MainActor func detectionStartedRecordingsRemainEligible() {
        let engine = RecordingEngine(settings: makeSettings())
        engine.meetingBeingRecorded = nil
        #expect(!engine.isAutoStopEligible)
        engine.meetingBeingRecorded = zoom
        #expect(engine.isAutoStopEligible)
    }

    // MARK: Matching the app

    /// Adoption reads the bundle identifiers of processes on the microphone and
    /// matches them against the watched list. Meet runs inside a Chrome helper
    /// process, so an exact-match rule would never adopt the browser the user
    /// spends all day in.
    @Test func meetInAChromeHelperMatchesChrome() {
        let apps = MeetingDetection.defaultApps
        #expect(MeetingDetection.match("com.google.Chrome.helper", in: apps)?.name
                == "Google Chrome")
        #expect(MeetingDetection.match("com.google.Chrome", in: apps)?.name
                == "Google Chrome")
    }

    @Test func anUnwatchedAppIsNotAdopted() {
        let apps = MeetingDetection.defaultApps
        #expect(MeetingDetection.match("com.apple.Music", in: apps) == nil)
        #expect(MeetingDetection.match("com.scribe.app", in: apps) == nil)
    }

    // MARK: The verification hook

    /// The synthetic offer exists to put the three surfaces on screen. It must
    /// not be able to invent a proposal to stop a recording that is not running.
    @Test @MainActor func aSyntheticOfferNeedsARunningRecording() {
        let engine = RecordingEngine(settings: makeSettings())
        #expect(engine.state == .idle)
        engine.raiseSyntheticMeetingEndOffer()
        #expect(engine.meetingEndOffer == nil)
        #expect(engine.meetingEndCountdownRemaining == nil)
    }

    // MARK: The settings that drive it

    @Test @MainActor func theCountdownDefaultsToAMinuteAndPersists() {
        let defaults = UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe-test-\(UUID().uuidString)")!
        let settings = Settings(defaults: defaults)
        #expect(settings.meetingAutoStopCountdown == 60)
        #expect(settings.meetingAutoStop == .ask)

        settings.meetingAutoStopCountdown = 120
        #expect(Settings(defaults: defaults).meetingAutoStopCountdown == 120)
    }

    /// The grace and the countdown are independent. Conflating them would mean
    /// you could not be both more certain and more forgiving.
    @Test @MainActor func theGraceAndTheCountdownAreSeparate() {
        let defaults = UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe-test-\(UUID().uuidString)")!
        let settings = Settings(defaults: defaults)
        settings.meetingAutoStopGrace = 300
        settings.meetingAutoStopCountdown = 30

        let reloaded = Settings(defaults: defaults)
        #expect(reloaded.meetingAutoStopGrace == 300)
        #expect(reloaded.meetingAutoStopCountdown == 30)
    }
}
