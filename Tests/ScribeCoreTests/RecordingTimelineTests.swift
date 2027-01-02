import Foundation
import Testing
@testable import ScribeCore

@Suite("RecordingTimeline")
struct RecordingTimelineTests {

    /// Media time must exclude paused time, wall time must include it.
    /// This is the property future transcript timestamps depend on.
    @Test func pauseSplitsWallAndMediaTime() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var timeline = RecordingTimeline()

        timeline.start(now: t0)                        // record 10 s
        timeline.pause(now: t0 + 10)
        timeline.resume(now: t0 + 40)                  // 30 s paused
        timeline.stop(now: t0 + 55)                    // record 15 s more

        #expect(timeline.mediaElapsed(now: t0 + 55) == 25)
        #expect(timeline.wallElapsed(now: t0 + 55) == 55)
        #expect(timeline.totalPausedDuration(now: t0 + 55) == 30)
        #expect(timeline.spans.count == 2)
        #expect(timeline.spans[1].mediaStart == 10)
    }

    @Test func mediaTimeMapsBackToWallClockAcrossAPause() {
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        var timeline = RecordingTimeline()
        timeline.start(now: t0)
        timeline.pause(now: t0 + 10)
        timeline.resume(now: t0 + 40)
        timeline.stop(now: t0 + 55)

        // 5 s of media is 5 s of wall clock: still in the first span.
        #expect(timeline.wallDate(forMedia: 5, now: t0 + 55) == t0 + 5)
        // 12 s of media lands 2 s into the second span, i.e. 42 s wall.
        #expect(timeline.wallDate(forMedia: 12, now: t0 + 55) == t0 + 42)

        // Forward direction, and a moment inside the pause has no media time.
        #expect(timeline.mediaTime(forWall: t0 + 45, now: t0 + 55) == 15)
        #expect(timeline.mediaTime(forWall: t0 + 25, now: t0 + 55) == nil)
    }

    @Test func multiplePausesAccumulateCorrectly() {
        let t0 = Date(timeIntervalSince1970: 3_000_000)
        var timeline = RecordingTimeline()
        timeline.start(now: t0)
        for i in 0..<5 {
            let base = t0 + TimeInterval(i * 20)
            timeline.pause(now: base + 10)
            timeline.resume(now: base + 20)
        }
        timeline.stop(now: t0 + 110)
        // Ten seconds recorded per 20 s cycle, plus the final 10 s span.
        #expect(timeline.mediaElapsed(now: t0 + 110) == 60)
        #expect(timeline.wallElapsed(now: t0 + 110) == 110)
    }

    @Test func stateTransitionsGuardTheButtons() {
        #expect(RecordingState.idle.canStart)
        #expect(!RecordingState.idle.canStop)
        #expect(RecordingState.recording.canPause)
        #expect(!RecordingState.recording.canResume)
        #expect(RecordingState.paused.canResume)
        #expect(RecordingState.paused.canStop)
    }

    /// The user's default for ambiguous Hindustani text is Urdu/Nastaliq. It is
    /// wired now even though transcription lands in a later milestone.
    @MainActor
    @Test func urduIsTheDefaultScriptPreference() {
        #expect(SettingsSnapshot().bitRatePerSource == 64_000)
        let settings = Settings(defaults: UserDefaults(suiteName: "\(NSTemporaryDirectory())scribe.tests.\(UUID())")!)
        #expect(settings.scriptPreference == .urduNastaliq)
        // Against `SettingsDefaults` rather than against literals, because
        // three of these differ by platform and the literals were the macOS
        // ones. A fresh Settings must agree with the declared default; what
        // that default *is* is asserted separately below.
        #expect(settings.autoStopAfter == SettingsDefaults.autoStopAfter)
        #expect(settings.segmentDuration == SettingsDefaults.segmentDuration)
        #expect(settings.liveTranscriptionEnabled == SettingsDefaults.liveTranscriptionEnabled)
    }

    /// The platform defaults are a decision, so they are pinned rather than
    /// left to whatever the code happens to say.
    ///
    /// Each iOS value follows from the phone being a battery-powered device
    /// with a locked screen and a small disk: segments roll more often because
    /// jetsam gives no warning and no chance to finalise a container, the timer
    /// stops at two hours because an unattended recorder flattens the battery,
    /// and live transcription is off because iOS refuses Metal to a
    /// backgrounded app.
    @Test func platformDefaultsAreTheOnesIntended() {
        #if os(macOS)
        #expect(SettingsDefaults.autoStopAfter == nil)          // runs indefinitely
        #expect(SettingsDefaults.segmentDuration == 300)
        #expect(SettingsDefaults.liveTranscriptionEnabled)
        #expect(SettingsDefaults.systemAudioEnabled)
        #else
        // Typed rather than written as a bare literal. `autoStopAfter` is
        // `TimeInterval?`, and comparing an optional against an integer
        // literal resolves to a comparison that is false for 7200.0 vs 7200 --
        // which only shows up on the platform whose default is non-nil.
        let twoHours: TimeInterval = 2 * 60 * 60
        #expect(SettingsDefaults.autoStopAfter == twoHours)
        #expect(SettingsDefaults.segmentDuration == 120)
        #expect(!SettingsDefaults.liveTranscriptionEnabled)
        // Not a preference: no iOS app can record another app's audio.
        #expect(!SettingsDefaults.systemAudioEnabled)
        #endif
    }
}
