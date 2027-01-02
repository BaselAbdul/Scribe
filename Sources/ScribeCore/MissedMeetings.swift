import Foundation

/// Calls in the calendar of which there is no recording.
///
/// Mentioned on Today and nowhere else. A notification about something that can no longer be
/// changed helps nobody.
public enum MissedMeetings {

    public static func find(events: [CalendarEventSummary], recordings: [(start: Date, end: Date)], silenced: Set<String>, since: Date, now: Date = Date()) -> [CalendarEventSummary] {
        Array(events.filter { event in
            event.hasCallLink && !event.isAllDay && !event.isDeclined && event.hasOtherAttendees && !silenced.contains(key(event.title))
                && event.end <= now && event.end > now.addingTimeInterval(-24 * 3_600) && event.start >= since
                && !recordings.contains { $0.start < event.end && $0.end > event.start }
        }.sorted { $0.start > $1.start }.prefix(2))
    }

    /// The same meeting next week has the same one.
    public static func key(_ title: String) -> String { title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }

    public static func hasCallLink(_ texts: [String]) -> Bool {
        texts.contains { text in
            let plain = text.lowercased()
            return ["zoom.us/", "meet.google.com/", "teams.microsoft.com/", "teams.live.com/", "webex.com/", "facetime.apple.com/", "whereby.com/", "app.slack.com/huddle", "gotomeeting.com/", "chime.aws/", "meet.jit.si/", "discord.gg/"].contains(where: plain.contains)
        }
    }
}
