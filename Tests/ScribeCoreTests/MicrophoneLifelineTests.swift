import Foundation
import Testing
@testable import ScribeCore

/// The safety guarantee: nothing that happens to a microphone ends a recording.
///
/// This is the most important test in the feature and it was written before the
/// feature. The user asked for mute mirroring and auto-stop, and then said,
/// unprompted, that a muted or briefly disconnected microphone must never stop
/// the recording — which outranks both. A meeting recorder that loses an hour
/// of a conversation because somebody unplugged a headset has done the one
/// thing its user cannot undo.
///
/// What makes the guarantee checkable rather than merely intended is the shape
/// of `MicrophoneVerdict`: there is no case in it that could ask for a stop. So
/// these tests do two jobs. They assert the behaviour of each event, and they
/// stand as the place where a future change that added a stop would have to
/// come and delete something.
@Suite("The microphone lifeline")
struct MicrophoneLifelineTests {

    /// Exhaustive over the enum, on purpose. `MicrophoneEvent` is `CaseIterable`
    /// so that a new event added later is covered here the moment it exists
    /// rather than the moment somebody remembers to add a case.
    ///
    /// That a verdict cannot stop a recording is a fact about the type and
    /// cannot be asserted at runtime — there is no case to look for. What this
    /// covers instead is the invariant that makes the absence survivable: an
    /// event that takes the microphone away must always leave the user a way to
    /// find out and a way back.
    @Test("Every event that silences the microphone explains itself or recovers")
    func silenceIsNeverUnexplained() {
        for event in MicrophoneEvent.allCases {
            let verdict = MicrophoneLifeline.verdict(for: event)
            guard !verdict.writesMicrophone else { continue }
            // Mute is the one silence with no message, and rightly: it is shown
            // continuously in the interface as a state, and a banner for every
            // toggle would be noise. Everything else has to say something.
            let explains = verdict.note != nil || event == .muted
            #expect(explains, "\(event) silences the microphone and says nothing")
            // And every silence has wording ready for the session, so the
            // transcript gap it produces is never bare.
            #expect(!MicrophoneLifeline.gapReason(for: event).isEmpty)
        }
    }

    /// A capture that is not running must always be either on its way back or
    /// explained as unrecoverable. The alternative is the failure this feature
    /// was built to remove: a microphone that quietly stays off for the rest of
    /// a meeting.
    @Test("A broken microphone is always either recovering or explained")
    func brokenMicrophoneNeverJustSitsThere() {
        for event in [MicrophoneEvent.captureFailed, .deviceLost, .permissionRevoked] {
            let verdict = MicrophoneLifeline.verdict(for: event)
            #expect(verdict.retriesUntilItWorks || verdict.note != nil,
                    "\(event) neither recovers nor explains itself")
        }
    }

    @Test("The enum is covered")
    func everyEventIsAccountedFor() {
        #expect(MicrophoneEvent.allCases.count == 8)
        #expect(MicrophoneLifeline.guarantee.contains("never stops a recording"))
    }

    @Test("Mute stops microphone writes and nothing else")
    func muteOnlyGatesTheMicrophone() {
        let muted = MicrophoneLifeline.verdict(for: .muted)
        #expect(muted.writesMicrophone == false)
        // The capture must not be touched. Stopping an AVAudioEngine is the
        // operation that can be refused when it is restarted, and a mute that
        // might fail to un-mute is worse than no mute at all.
        #expect(muted.rebuildsCapture == false)
        #expect(muted.retriesUntilItWorks == false)
        // Muting yourself is not a fault and must not be reported as one.
        #expect(muted.isProblem == false)
        #expect(muted.note == nil)
    }

    @Test("Unmute restores writes")
    func unmuteRestoresWrites() {
        let unmuted = MicrophoneLifeline.verdict(for: .unmuted)
        #expect(unmuted.writesMicrophone)
        #expect(unmuted.rebuildsCapture == false)
        #expect(unmuted.isProblem == false)
    }

    /// The case that used to lose a microphone for the rest of a recording: a
    /// rebuild that threw left the engine with no capture and a guard that
    /// refused to try again, so one unlucky moment while a device settled was
    /// permanent.
    @Test("A failed capture keeps retrying instead of giving up")
    func captureFailureRetries() {
        let failed = MicrophoneLifeline.verdict(for: .captureFailed)
        #expect(failed.retriesUntilItWorks)
        #expect(failed.isProblem)
        #expect(failed.note?.contains("Recording continues") == true)
    }

    @Test("A disconnected microphone is not reported as a fault")
    func deviceLossIsNotAFault() {
        let lost = MicrophoneLifeline.verdict(for: .deviceLost)
        #expect(lost.retriesUntilItWorks)
        // Unplugging a headset is a thing people do. It gets a sentence saying
        // the recording is still going, not an error banner.
        #expect(lost.isProblem == false)
        #expect(lost.note?.contains("Recording continues") == true)
    }

    /// A revoked grant is the one failure with no point in retrying: every
    /// start will throw until the user goes and changes it back, and a timer
    /// that never terminates is not a recovery strategy.
    @Test("A revoked permission stops retrying but not recording")
    func revokedPermissionDoesNotLoop() {
        let revoked = MicrophoneLifeline.verdict(for: .permissionRevoked)
        #expect(revoked.writesMicrophone == false)
        #expect(revoked.rebuildsCapture == false)
        #expect(revoked.retriesUntilItWorks == false)
        #expect(revoked.isProblem)
        #expect(revoked.note?.contains("system audio") == true)
    }

    @Test("A device change rebuilds without gating the microphone")
    func deviceChangeRebuilds() {
        let changed = MicrophoneLifeline.verdict(for: .deviceChanged)
        #expect(changed.rebuildsCapture)
        // Writes stay open through the rebuild. Gating them would mean an
        // un-gate that has to be remembered on a path that has just proved it
        // can fail.
        #expect(changed.writesMicrophone)
    }

    @Test("Every gap reason reads as a sentence a user could act on")
    func gapReasonsAreLegible() {
        #expect(MicrophoneLifeline.gapReason(for: .muted) == "the microphone was muted")
        #expect(MicrophoneLifeline.gapReason(for: .deviceLost)
                    .contains("disconnected"))
        #expect(MicrophoneLifeline.gapReason(for: .permissionRevoked)
                    .contains("access"))
    }
}

/// Muted stretches are written onto the session so a transcript gap has an
/// explanation attached rather than looking like a fault.
@Suite("Microphone gaps on a session")
struct MicrophoneGapTests {

    @Test("A session with no gaps says nothing")
    func silenceWhenNothingHappened() {
        var session = Session()
        #expect(session.microphoneGapSummary == nil)
        session.microphoneGaps = []
        #expect(session.microphoneGapSummary == nil)
    }

    @Test("A muted stretch is summarised with its reason")
    func mutedStretchIsExplained() throws {
        var session = Session()
        session.microphoneGaps = [
            Session.MicrophoneGap(startMediaTime: 252,
                                  endMediaTime: 510,
                                  reason: "the microphone was muted")
        ]
        let summary = try #require(session.microphoneGapSummary)
        #expect(summary.contains("4:12"))
        #expect(summary.contains("8:30"))
        #expect(summary.contains("muted"))
        // The point of the whole feature: the user has to be able to see that
        // the other half of the recording is intact.
        #expect(summary.contains("System audio was recorded throughout"))
    }

    @Test("A gap still open at the end says so")
    func openGapRunsToTheEnd() throws {
        var session = Session()
        session.microphoneGaps = [
            Session.MicrophoneGap(startMediaTime: 60,
                                  endMediaTime: nil,
                                  reason: "the microphone was muted")
        ]
        let summary = try #require(session.microphoneGapSummary)
        #expect(summary.contains("the end"))
        #expect(session.microphoneGaps?[0].duration == nil)
    }

    /// The whole library on this machine predates this field. Every one of
    /// those `session.json` files has to keep decoding, and has to decode as
    /// "never tracked" rather than as "tracked, none happened".
    @Test("Sessions recorded before gaps existed still decode")
    func legacySessionsDecode() throws {
        let legacy = """
        {"id":"\(UUID().uuidString)","title":"Standup","createdAt":768000000,
         "duration":900,"timeline":{"spans":[]},"tracks":[],"pauseCount":0,
         "transcript":[]}
        """
        let decoded = try JSONDecoder().decode(Session.self, from: Data(legacy.utf8))
        #expect(decoded.microphoneGaps == nil)
        #expect(decoded.microphoneGapSummary == nil)
    }

    @Test("A session round-trips its gaps")
    func gapsRoundTrip() throws {
        var session = Session(title: "Weekly")
        session.microphoneGaps = [
            Session.MicrophoneGap(startMediaTime: 10, endMediaTime: 40,
                                  reason: "the microphone was muted"),
            Session.MicrophoneGap(startMediaTime: 90, endMediaTime: nil,
                                  reason: "the microphone was disconnected")
        ]
        let data = try JSONEncoder().encode(session)
        let back = try JSONDecoder().decode(Session.self, from: data)
        #expect(back.microphoneGaps?.count == 2)
        #expect(back.microphoneGaps?[0].duration == 30)
        #expect(back.microphoneGaps?[1].endMediaTime == nil)
    }
}
