import Foundation
import Testing
@testable import ScribeCore

/// When Scribe decides a meeting is over — and, far more often, when it decides
/// it is not.
///
/// The asymmetry is the design. Stopping late costs a few megabytes of an empty
/// room. Stopping early costs the end of a conversation, which is usually where
/// the decisions are and is not recoverable at any price. So most of these
/// tests are about refusing to stop.
@Suite("Deciding that a meeting has ended")
struct MeetingEndTests {

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func decide(response: MeetingEnd.Response = .automatic,
                        eligible: Bool = true,
                        releasedSecondsAgo: TimeInterval? = nil,
                        offeredSecondsAgo: TimeInterval? = nil,
                        scheduledEnd: Date? = nil,
                        grace: TimeInterval = MeetingEnd.defaultGrace,
                        countdown: TimeInterval = MeetingEnd.defaultCountdown)
        -> MeetingEnd.Decision {
        MeetingEnd.decide(response: response,
                          isEligible: eligible,
                          releasedAt: releasedSecondsAgo.map { now.addingTimeInterval(-$0) },
                          offeredAt: offeredSecondsAgo.map { now.addingTimeInterval(-$0) },
                          scheduledEnd: scheduledEnd,
                          grace: grace,
                          countdown: countdown,
                          now: now)
    }

    // MARK: The refusals

    @Test("An app still using the microphone is still in a meeting")
    func holdingMeansRunning() {
        #expect(decide(releasedSecondsAgo: nil).isKeepRecording)
    }

    /// The single most important case: a mute, a reconnect, a headset being
    /// swapped. All of them look exactly like the call ending for a few
    /// seconds, and none of them are.
    @Test("A brief release is not the end of a call")
    func briefReleaseIsNotTheEnd() {
        #expect(decide(releasedSecondsAgo: 1).isKeepRecording)
        #expect(decide(releasedSecondsAgo: 30).isKeepRecording)
        #expect(decide(releasedSecondsAgo: 119).isKeepRecording)
    }

    @Test("Turned off means never")
    func offMeansNever() {
        #expect(decide(response: .off, releasedSecondsAgo: 6_000).isKeepRecording)
    }

    /// Eligibility is now about evidence rather than about who pressed Record:
    /// a recording with no watched conferencing app ever on the microphone has
    /// nothing to conclude an ending from, so nothing is concluded.
    @Test("A recording with no meeting app in it is never stopped")
    func recordingsWithoutAMeetingAreLeftAlone() {
        #expect(decide(eligible: false, releasedSecondsAgo: 6_000).isKeepRecording)
        #expect(decide(response: .ask, eligible: false,
                       releasedSecondsAgo: 6_000).isKeepRecording)
    }

    @Test("The calendar makes it wait longer, never shorter")
    func calendarOnlyExtends() {
        let stillBooked = now.addingTimeInterval(30 * 60)
        // Past the ordinary grace, but the slot is still running, so the
        // release is more likely a reconnect than an ending.
        #expect(decide(releasedSecondsAgo: 150, scheduledEnd: stillBooked).isKeepRecording)
        // The same release with no calendar event would have stopped.
        #expect(decide(releasedSecondsAgo: 150).isStop)
    }

    /// The failure the brief called out by name: a meeting running over its
    /// scheduled end must not be cut off. Nothing about a scheduled end that
    /// has passed is, on its own, a reason to stop anything.
    @Test("A meeting running over its scheduled end is not cut off")
    func overrunIsNotCutOff() {
        let endedAnHourAgo = now.addingTimeInterval(-3_600)
        // The app is still on the call. The calendar is simply wrong.
        #expect(decide(releasedSecondsAgo: nil, scheduledEnd: endedAnHourAgo).isKeepRecording)
    }

    @Test("A calendar event that has already ended does not extend the wait")
    func pastEventsDoNotExtend() {
        let endedAnHourAgo = now.addingTimeInterval(-3_600)
        #expect(MeetingEnd.requiredGrace(grace: 120, scheduledEnd: endedAnHourAgo, now: now) == 120)
        #expect(MeetingEnd.requiredGrace(grace: 120,
                                         scheduledEnd: now.addingTimeInterval(600),
                                         now: now) == 240)
        #expect(MeetingEnd.requiredGrace(grace: 120, scheduledEnd: nil, now: now) == 120)
    }

    // MARK: Actually stopping

    @Test("A release that outlasts the grace period ends the recording")
    func sustainedReleaseStops() {
        #expect(decide(releasedSecondsAgo: 121).isStop)
        #expect(decide(releasedSecondsAgo: 600).isStop)
    }

    @Test("Warn-only proposes and never acts")
    func warnOnlyNeverStops() {
        // However long it has been, and however long the warning has stood.
        #expect(decide(response: .warnOnly, releasedSecondsAgo: 300).isConfirm)
        #expect(decide(response: .warnOnly, releasedSecondsAgo: 86_400,
                       offeredSecondsAgo: 86_400).isConfirm)
        #expect(decide(response: .warnOnly, releasedSecondsAgo: 300).isStop == false)
    }

    // MARK: The countdown

    /// Nothing counts down until the grace period has already decided the
    /// meeting is over. The two periods are not additive safeguards against the
    /// same doubt — the first establishes the fact, the second is a chance to
    /// contradict it.
    @Test("The countdown does not begin before the grace period is served")
    func countdownWaitsForTheGrace() {
        #expect(decide(response: .ask, releasedSecondsAgo: 60).isKeepRecording)
        #expect(decide(response: .ask, releasedSecondsAgo: 119).isKeepRecording)
        #expect(decide(response: .ask, releasedSecondsAgo: 121).isCountdown)
    }

    /// The clock starts when the warning goes up, not when the microphone was
    /// released. Somebody who was away for the whole grace period still gets
    /// the full minute from the moment there is something to answer.
    @Test("A warning that has just gone up offers the whole countdown")
    func countdownStartsFull() {
        let decision = decide(response: .ask, releasedSecondsAgo: 9_999)
        #expect(decision.remaining == MeetingEnd.defaultCountdown)
    }

    @Test("The countdown runs down and then stops the recording")
    func countdownRunsOut() {
        #expect(decide(response: .ask, releasedSecondsAgo: 200,
                       offeredSecondsAgo: 10).remaining == 50)
        #expect(decide(response: .ask, releasedSecondsAgo: 200,
                       offeredSecondsAgo: 59).remaining == 1)
        #expect(decide(response: .ask, releasedSecondsAgo: 200,
                       offeredSecondsAgo: 60).isStop)
        #expect(decide(response: .ask, releasedSecondsAgo: 200,
                       offeredSecondsAgo: 600).isStop)
    }

    @Test("A longer countdown is honoured")
    func countdownIsConfigurable() {
        #expect(decide(response: .ask, releasedSecondsAgo: 200,
                       offeredSecondsAgo: 100, countdown: 300).remaining == 200)
        #expect(decide(response: .ask, releasedSecondsAgo: 200,
                       offeredSecondsAgo: 100, countdown: 30).isStop)
    }

    /// The worst failure this feature could have is stopping a recording of a
    /// meeting that had resumed. A countdown is only ever reached through a
    /// sustained release, so the app coming back takes `releasedAt` away and
    /// the decision reverts on its own — the engine withdraws the offer with
    /// it.
    @Test("A call that comes back cancels everything, however far the countdown got")
    func aReturningCallCancelsTheCountdown() {
        #expect(decide(response: .ask, releasedSecondsAgo: nil,
                       offeredSecondsAgo: 59).isKeepRecording)
    }

    /// Automatic keeps its meaning: no warning, no countdown, no waiting past
    /// the grace.
    @Test("Automatic stops without counting down")
    func automaticDoesNotCountDown() {
        let decision = decide(response: .automatic, releasedSecondsAgo: 121)
        #expect(decision.isStop)
        #expect(decision.isCountdown == false)
    }

    /// The stored setting from before the countdown existed was `"ask"`, and it
    /// has to land on the behaviour that counts down rather than on the one
    /// that waits for ever — otherwise every existing install keeps the bug.
    @Test("The stored value ask is the countdown policy")
    func askIsTheCountdownPolicy() {
        #expect(MeetingEnd.Response(rawValue: "ask") == .ask)
        #expect(decide(response: .ask, releasedSecondsAgo: 300).isCountdown)
    }

    @Test("A longer grace is honoured")
    func graceIsConfigurable() {
        #expect(decide(releasedSecondsAgo: 200, grace: 600).isKeepRecording)
        #expect(decide(releasedSecondsAgo: 700, grace: 600).isStop)
    }

    /// Two windows that disagreed about what counts as "the same call" would be
    /// a bug waiting for the interval between them: the prompt policy would
    /// treat an unmute as a continuation while this treated it as an ending, or
    /// the reverse.
    @Test("The grace period is the same window the prompt policy calls one call")
    func oneDefinitionOfTheSameCall() {
        #expect(MeetingEnd.defaultGrace == MeetingPromptPolicy.sameCallGap)
    }

    @Test("Every decision explains itself")
    func decisionsCarryReasons() {
        for decision in [decide(releasedSecondsAgo: nil),
                         decide(releasedSecondsAgo: 10),
                         decide(response: .off, releasedSecondsAgo: 999),
                         decide(eligible: false, releasedSecondsAgo: 999),
                         decide(response: .warnOnly, releasedSecondsAgo: 999),
                         decide(response: .ask, releasedSecondsAgo: 999),
                         decide(response: .ask, releasedSecondsAgo: 999,
                                offeredSecondsAgo: 999),
                         decide(releasedSecondsAgo: 999)] {
            #expect(!decision.reason.isEmpty)
        }
    }

    @Test("Every policy says what it will do")
    func everyPolicyIsDescribed() {
        for response in MeetingEnd.Response.allCases {
            #expect(!response.label.isEmpty)
            #expect(!response.detail.isEmpty)
        }
    }
}

extension MeetingEnd.Decision {
    var isKeepRecording: Bool { if case .keepRecording = self { return true }; return false }
    var isConfirm: Bool { if case .confirm = self { return true }; return false }
    var isCountdown: Bool { if case .countdown = self { return true }; return false }
    var isStop: Bool { if case .stop = self { return true }; return false }

    /// Seconds left, or `nil` when this decision has no deadline.
    var remaining: TimeInterval? {
        if case .countdown(_, let remaining) = self { return remaining }
        return nil
    }

    var reason: String {
        switch self {
        case .keepRecording(let r), .confirm(let r), .stop(let r): r
        case .countdown(let r, _): r
        }
    }
}
