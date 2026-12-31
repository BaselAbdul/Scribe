import Foundation

/// When a detected meeting has actually ended, and what to do about it.
///
/// There are two signals available and they are not equal.
///
/// **The conferencing app releasing the microphone** is evidence about the
/// world: the call is over, or at least this machine is no longer in it. It is
/// the one this trusts.
///
/// **The calendar event's end time** is evidence about somebody's intentions
/// three weeks ago. Meetings run over constantly, and a recorder that stopped
/// at the scheduled end would cut off precisely the part people stayed late
/// for — which is usually the part worth having. So the calendar never stops a
/// recording here. Its only job is to make this *more* patient: while the
/// scheduled slot is still running, a microphone that went quiet is more likely
/// to be a reconnect than an ending, so the grace period doubles.
///
/// That asymmetry is the whole design. Every knob in this file can make the
/// recorder wait longer and none of them can make it stop sooner, because the
/// two failure modes are not the same size. A quiet tail on the end of a
/// recording costs a few megabytes and five seconds of scrubbing. A recording
/// that stopped four minutes before the decision everyone was waiting for
/// cannot be recovered at any price.
public enum MeetingEnd {

    /// What to do when a meeting looks finished.
    public enum Response: String, Codable, CaseIterable, Sendable {
        /// Never stop on its own. Recordings end when the user says so.
        case off
        /// Say so, and keep recording until answered — indefinitely if it never
        /// is.
        ///
        /// This was what `ask` did, and it is kept because "tell me but never
        /// act" is a coherent thing to want. It is no longer the default,
        /// because a prompt nobody is there to answer is indistinguishable from
        /// no prompt at all: the recording runs on for the rest of the day.
        case warnOnly
        /// Say so, then stop when the countdown runs out unless told otherwise.
        /// The default.
        ///
        /// The raw value stays `"ask"` so that a setting already stored from
        /// before this existed lands here rather than needing a migration —
        /// which matters, because the stored value is the broken behaviour and
        /// a new case would have left it in place.
        case ask
        /// Stop without asking.
        case automatic

        public var label: String {
            switch self {
            case .off: "Keep recording until I stop it"
            case .warnOnly: "Tell me, but keep recording"
            case .ask: "Tell me, then stop automatically"
            case .automatic: "Stop immediately, without warning"
            }
        }

        /// One line saying what will actually happen, for the settings picker.
        public var detail: String {
            switch self {
            case .off:
                "Scribe never ends a recording on its own."
            case .warnOnly:
                "A notice appears when the call ends. The recording carries on "
                + "until you stop it."
            case .ask:
                "A notice appears when the call ends, counts down, and stops the "
                + "recording unless you say to keep going."
            case .automatic:
                "The recording stops as soon as the call has been over for the "
                + "grace period. No notice, no countdown."
            }
        }
    }

    public enum Decision: Equatable, Sendable {
        /// Nothing to do, with the reason it is not time yet.
        case keepRecording(String)
        /// Put it to the user. The recording continues while they decide, and
        /// continues indefinitely if they never do.
        case confirm(String)
        /// Put it to the user with a deadline attached. The recording continues
        /// until `remaining` reaches zero, and the number is carried here rather
        /// than recomputed by the interface so that what is counted down on
        /// screen is the same quantity that will actually end the recording.
        case countdown(String, remaining: TimeInterval)
        case stop(String)
    }

    /// How long the microphone has to stay released before the call counts as
    /// over.
    ///
    /// Two minutes, and deliberately the same two minutes as
    /// `MeetingPromptPolicy.sameCallGap`, because it is the same judgement made
    /// for the opposite purpose. That constant exists because muting in Zoom
    /// drops and retakes the microphone, and without it every unmute looked
    /// like a new meeting. Here, the same gap is what stops every unmute
    /// looking like the end of one. Two windows that disagreed about what
    /// counts as "the same call" would be a bug waiting for the interval
    /// between them.
    public static let defaultGrace: TimeInterval = MeetingPromptPolicy.sameCallGap

    /// How long the warning stands before the recording stops.
    ///
    /// A minute. It is not a second grace period — the evidence is already in
    /// by the time it starts — it is time for a person to notice and object.
    /// Long enough to read a notification, reach the machine and press a
    /// button; short enough that walking away still ends the recording, which
    /// is the entire point of the feature.
    public static let defaultCountdown: TimeInterval = 60

    /// Decides, from the state of a running meeting recording.
    ///
    /// - Parameters:
    ///   - releasedAt: When the conferencing app last let go of the microphone,
    ///     or `nil` if it is holding it right now.
    ///   - offeredAt: When the warning went up, or `nil` if it has not yet.
    ///     Only consulted for `.ask`, and it is what turns a standing warning
    ///     into a deadline.
    ///   - scheduledEnd: The end of the calendar event this recording is named
    ///     after, if it has one.
    ///   - grace: How long a release has to persist. See `defaultGrace`.
    ///   - countdown: How long the warning stands. See `defaultCountdown`.
    ///   - isEligible: Whether this recording is one auto-stop is allowed to
    ///     touch at all — meaning a watched conferencing app was genuinely
    ///     using the microphone while it ran.
    public static func decide(response: Response,
                              isEligible: Bool,
                              releasedAt: Date?,
                              offeredAt: Date? = nil,
                              scheduledEnd: Date? = nil,
                              grace: TimeInterval = defaultGrace,
                              countdown: TimeInterval = defaultCountdown,
                              now: Date = Date()) -> Decision {
        guard response != .off else {
            return .keepRecording("Automatic stopping is turned off")
        }
        guard isEligible else {
            // No watched conferencing app was ever seen on the microphone while
            // this recording ran, so there is no evidence a meeting ended —
            // there is no evidence a meeting happened. Nothing to act on.
            return .keepRecording("No meeting app was using the microphone during this recording")
        }
        guard let releasedAt else {
            return .keepRecording("The meeting app is still using the microphone")
        }

        let waited = now.timeIntervalSince(releasedAt)
        let required = requiredGrace(grace: grace, scheduledEnd: scheduledEnd, now: now)
        guard waited >= required else {
            let left = Int((required - waited).rounded(.up))
            return .keepRecording("The microphone has only been free for "
                                  + "\(Int(waited))s; waiting \(left)s more")
        }

        let reason = "The meeting app stopped using the microphone "
                   + "\(Int(waited / 60)) minute(s) ago"

        switch response {
        case .off:
            return .keepRecording("Automatic stopping is turned off")
        case .automatic:
            return .stop(reason)
        case .warnOnly:
            return .confirm(reason)
        case .ask:
            // The clock starts when the warning goes up, not when the
            // microphone was released. Somebody who was away for the whole
            // grace period still gets the full minute to object from the moment
            // there is something to object to.
            guard let offeredAt else { return .countdown(reason, remaining: countdown) }
            let remaining = countdown - now.timeIntervalSince(offeredAt)
            return remaining > 0 ? .countdown(reason, remaining: remaining) : .stop(reason)
        }
    }

    /// The grace period actually applied, which is the base one or twice it.
    ///
    /// Exposed so the interface can show a countdown that matches what will
    /// happen, rather than one derived from the setting and then contradicted.
    public static func requiredGrace(grace: TimeInterval,
                                     scheduledEnd: Date?,
                                     now: Date = Date()) -> TimeInterval {
        guard let scheduledEnd, now < scheduledEnd else { return grace }
        // Still inside the booked slot. Bounded at double rather than "wait
        // until the event ends", which sounds more principled and is worse: a
        // meeting that genuinely finishes forty minutes early would record
        // forty minutes of an empty room, and the calendar is not good enough
        // evidence to buy that.
        return grace * 2
    }
}
