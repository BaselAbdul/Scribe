import Foundation
import Testing
@testable import ScribeCore

/// A call that was in the calendar and left no recording.
@Suite("MissedMeetings")
struct MissedMeetingsTests {
    static let noon = Date(timeIntervalSince1970: 1_798_700_400)
    static func event(_ title: String, _ hoursAgo: Double, minutes: Double = 30, link: Bool = true, declined: Bool = false, allDay: Bool = false, others: Bool = true) -> CalendarEventSummary {
        let start = noon.addingTimeInterval(-hoursAgo * 3_600)
        return CalendarEventSummary(title: title, start: start, end: start.addingTimeInterval(minutes * 60), isAllDay: allDay, isDeclined: declined, hasOtherAttendees: others, hasCallLink: link)
    }
    static func recording(_ hoursAgo: Double, minutes: Double = 30) -> (start: Date, end: Date) { let start = noon.addingTimeInterval(-hoursAgo * 3_600); return (start, start.addingTimeInterval(minutes * 60)) }
    static func find(_ events: [CalendarEventSummary], _ recordings: [(start: Date, end: Date)] = [], silenced: Set<String> = [], since: Date = .distantPast) -> [String] {
        MissedMeetings.find(events: events, recordings: recordings, silenced: silenced, since: since, now: noon).map(\.title)
    }

    @Test("A call without a recording is mentioned, latest first and two at most")
    func missed() {
        #expect(Self.find([Self.event("Sprint review", 3)]) == ["Sprint review"])
        #expect(Self.find([Self.event("a", 5), Self.event("b", 3), Self.event("c", 2)]) == ["c", "b"])
    }

    @Test("One that was recorded is not, even if the recording began late or ended early")
    func recorded() {
        #expect(Self.find([Self.event("Sprint review", 3)], [Self.recording(3)]).isEmpty)
        #expect(Self.find([Self.event("Sprint review", 3)], [Self.recording(2.8, minutes: 5)]).isEmpty)
        #expect(Self.find([Self.event("Sprint review", 3)], [Self.recording(4, minutes: 20)]) == ["Sprint review"])
    }

    @Test("What is no call, was declined, lasts all day, or is not over yet is left out")
    func ignored() {
        #expect(Self.find([Self.event("Gym", 3, link: false), Self.event("All-hands", 3, declined: true), Self.event("Holiday", 3, allDay: true), Self.event("Focus", 3, others: false), Self.event("Now", 0.2), Self.event("Long ago", 60)]).isEmpty)
    }

    @Test("It learns from being told to stop, and does not dig in the time before it could know")
    func silenced() {
        #expect(Self.find([Self.event("Daily Stand-up", 3)], silenced: [MissedMeetings.key("daily stand-up ")]).isEmpty)
        #expect(Self.find([Self.event("Sprint review", 3)], since: Self.noon.addingTimeInterval(-3_600)).isEmpty)
    }

    @Test("A link to a call is recognised wherever it was put", arguments: [
        ("https://us02web.zoom.us/j/123", true), ("Join: https://meet.google.com/abc-defg-hij", true), ("https://teams.microsoft.com/l/meetup-join/x", true), ("https://example.webex.com/meet/x", true),
        ("Room 4, second floor", false), ("https://example.com/agenda", false), ("", false),
    ])
    func links(text: String, expected: Bool) { #expect(MissedMeetings.hasCallLink([text]) == expected) }
}
