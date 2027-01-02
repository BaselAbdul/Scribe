import Foundation

/// A calendar event, reduced to what naming a recording needs.
///
/// Deliberately not `EKEvent`: this keeps the choosing logic testable without a
/// calendar database, and keeps `ScribeCore` free of EventKit so the same rules
/// run on both platforms with only the fetching written twice.
public struct CalendarEventSummary: Sendable, Equatable {
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// Whether the user declined the invitation. A declined meeting is on the
    /// calendar but is not the meeting being recorded.
    public var isDeclined: Bool
    /// More than one attendee. A solo block called "Focus" is on the calendar
    /// at the same moment and is not what the recording is of.
    public var hasOtherAttendees: Bool
    /// The others, by name.
    public var invited: [String] = []
    /// It can be joined from a computer.
    public var hasCallLink = false

    public init(title: String,
                start: Date,
                end: Date,
                isAllDay: Bool = false,
                isDeclined: Bool = false,
                hasOtherAttendees: Bool = true,
                invited: [String] = [],
                hasCallLink: Bool = false) {
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.isDeclined = isDeclined
        self.hasOtherAttendees = hasOtherAttendees
        self.invited = invited
        self.hasCallLink = hasCallLink
    }

    public var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// Picks the calendar event a recording is most likely to be of.
///
/// The problem this solves is that the user has 48 recordings called "Recording
/// Sep 9, 03:25" and no way to tell them apart. The calendar already knows what
/// they were doing.
///
/// The hard part is not reading the calendar, it is choosing between the four
/// things on it at 11:00 on a Tuesday — a declined all-hands, an all-day
/// "PTO: Sam", a personal "Gym", and the stand-up that is actually happening.
/// Getting that wrong is worse than not naming the recording at all, because a
/// confidently wrong name is one the user will trust.
public enum CalendarNaming {

    /// How far either side of the start of a recording to look.
    ///
    /// Asymmetric on purpose. People join late far more often than they start
    /// recording before the invitation begins, so the window reaches further
    /// back — but only far enough to catch someone joining a few minutes into
    /// a call, not far enough to name a recording after the meeting before it.
    public static let lookBehind: TimeInterval = 10 * 60
    public static let lookAhead: TimeInterval = 5 * 60

    /// The best event for a recording that started at `date`, or `nil`.
    ///
    /// `nil` is a perfectly good answer and the caller must be able to live
    /// with it — the current clock-based name is a poor title but never a
    /// misleading one.
    public static func bestEvent(at date: Date,
                                 among events: [CalendarEventSummary]) -> CalendarEventSummary? {
        let plausible = events.filter { isPlausible($0, at: date) }
        guard !plausible.isEmpty else { return nil }
        // Prefer an event already under way: if the recording starts inside a
        // meeting, that meeting is the answer regardless of what else is
        // nearby. Among equals the shorter event wins, because a 30-minute
        // stand-up inside a 4-hour "Workshop" block is the specific thing
        // happening and the block is the container.
        return plausible.min { a, b in
            let aCovers = covers(a, date), bCovers = covers(b, date)
            if aCovers != bCovers { return aCovers }
            if a.duration != b.duration { return a.duration < b.duration }
            return abs(a.start.timeIntervalSince(date)) < abs(b.start.timeIntervalSince(date))
        }
    }

    /// Whether an event could be what is being recorded.
    public static func isPlausible(_ event: CalendarEventSummary, at date: Date) -> Bool {
        guard !event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        // An all-day event is a label on the day — "PTO: Sam", "Q3 launch" —
        // not a thing with a start time that anybody records.
        guard !event.isAllDay else { return false }
        // Declining an invitation and then recording that meeting is not a
        // combination worth guessing at.
        guard !event.isDeclined else { return false }
        // A solo block is a note to self, not a meeting. This is the rule most
        // likely to be wrong for a user who records their own dictation, which
        // is why a wrong guess here still leaves them with the clock-based name
        // rather than a bad one.
        guard event.hasOtherAttendees else { return false }
        if covers(event, date) { return true }
        return date >= event.start.addingTimeInterval(-lookAhead)
            && date <= event.start.addingTimeInterval(lookBehind)
    }

    private static func covers(_ event: CalendarEventSummary, _ date: Date) -> Bool {
        date >= event.start && date < event.end
    }

    /// The title to give a recording, trimmed and bounded.
    ///
    /// Length is capped because a calendar title can be a paragraph — invitation
    /// subjects routinely carry a dial-in and an agenda — and the sessions list
    /// shows one line.
    public static func title(from event: CalendarEventSummary,
                             limit: Int = 80) -> String {
        let trimmed = event.title
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        // Cut at a word boundary: a title chopped mid-word reads as corruption.
        let clipped = trimmed.prefix(limit)
        if let space = clipped.lastIndex(of: " "), clipped.distance(from: clipped.startIndex, to: space) > limit / 2 {
            return clipped[..<space].trimmingCharacters(in: .whitespaces) + "…"
        }
        return clipped.trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Whether a session's title may be replaced by a calendar one.
    ///
    /// The one rule that matters: a title the user typed is never touched. A
    /// recorder that renames the user's own work is worse than one that never
    /// names anything.
    public static func mayRename(_ session: Session) -> Bool {
        !session.hasUserTitle
    }
}
