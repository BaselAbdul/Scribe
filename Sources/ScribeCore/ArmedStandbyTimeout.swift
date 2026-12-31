import Foundation

/// The range, the presets and the wording for how long armed standby holds the
/// microphone before it disarms itself.
///
/// Gathered in one place because the number has three owners that must agree:
/// `Settings` clamps whatever it reads off disk, the phone's Record screen
/// offers it and lets the user type a value of their own, and the engine says
/// out loud how long it waited when it disarms. When those three disagreed the
/// symptom was a picker that could not display the value it had stored.
public enum ArmedStandbyTimeout {

    /// No automatic turn-off. The engine already reads any non-positive
    /// timeout this way — `scheduleArmedIdleDisarm` schedules nothing and
    /// `armedIdleRemaining` returns nil — so "never" needs no separate flag,
    /// only a stored zero that survives a relaunch.
    public static let never: TimeInterval = 0

    /// A minute. Below this the mode cannot do its job: arming and walking to
    /// the meeting room takes longer than the timeout would allow.
    public static let minimum: TimeInterval = 60

    /// Twelve hours, which is a working day plus the commute at each end.
    ///
    /// The ceiling is not the ceiling on the feature — `never` is above it —
    /// it is the point past which a *number* stops being a useful way to say
    /// what the user means. Somebody who wants more than a day of standby is
    /// not asking for fourteen hours rather than twelve, they are asking for
    /// it to stay on until they turn it off, and that is a different choice
    /// with a different warning attached to it.
    public static let maximum: TimeInterval = 12 * 60 * 60

    /// An hour: long enough for the meeting the mode was armed for, short
    /// enough to bound the cost of forgetting.
    public static let `default`: TimeInterval = 60 * 60

    /// Above this the card's warning gets louder. Half a working day of a lit
    /// orange indicator is a different proposition from the hour around a
    /// meeting, and the interface should not present them in the same voice.
    public static let longThreshold: TimeInterval = 6 * 60 * 60

    /// The offered values, shortest first. `never` is not among them: it is
    /// offered separately because choosing it is confirmed rather than picked.
    public static let presets: [TimeInterval] = [
        15 * 60, 30 * 60, 60 * 60, 2 * 60 * 60,
        4 * 60 * 60, 6 * 60 * 60, 8 * 60 * 60, 12 * 60 * 60,
    ]

    /// Brings any value — a preset, something the user typed, or whatever a
    /// previous version of the app left on disk — into the supported range.
    ///
    /// Zero is preserved as "never" rather than raised to the minimum, because
    /// zero is a choice. Anything negative or non-finite is corruption rather
    /// than a choice, and resolves to the default: reading it as "never" would
    /// turn a damaged preferences file into an always-open microphone, which
    /// is the one direction this must not fail in.
    public static func clamp(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite, value >= 0 else { return `default` }
        guard value > 0 else { return never }
        return min(maximum, max(minimum, value.rounded()))
    }

    /// Whether a value is one of the offered presets, so the interface knows
    /// when it has to render the user's own number instead.
    public static func isPreset(_ value: TimeInterval) -> Bool {
        presets.contains(value)
    }

    /// Whether a value deserves the louder version of the battery warning.
    public static func isLong(_ value: TimeInterval) -> Bool {
        value == never || value >= longThreshold
    }

    /// "Never", "15 minutes", "1 hour", "1 hour 30 minutes".
    ///
    /// Spelled out rather than run through a `DateComponentsFormatter` so the
    /// same string works as a picker row and inside a sentence — the formatter's
    /// abbreviated styles ("1h 30m") read as a stopwatch, and its full style
    /// puts a comma in the middle that a sentence then has to work around.
    public static func label(_ value: TimeInterval) -> String {
        let clamped = clamp(value)
        guard clamped > 0 else { return "Never" }
        let totalMinutes = Int((clamped / 60).rounded())
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        switch (hours, minutes) {
        case (0, let m): return count(m, "minute")
        case (let h, 0): return count(h, "hour")
        case (let h, let m): return count(h, "hour") + " " + count(m, "minute")
        }
    }

    private static func count(_ n: Int, _ noun: String) -> String {
        "\(n) \(noun)\(n == 1 ? "" : "s")"
    }
}
