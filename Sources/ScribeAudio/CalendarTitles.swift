import EventKit
import Foundation
import OSLog
import ScribeCore

/// Reads the calendar, so recordings can be named after the meeting they are of.
///
/// EventKit exists on both macOS and iOS and this file is written to be used
/// unchanged by both; the only per-platform work is the usage description in
/// each `Info.plist`. The choosing logic is not here — it is in
/// `CalendarNaming`, so it can be tested without a calendar database.
///
/// Everything here is written to fail quietly. A recorder whose recording fails
/// because a calendar lookup failed would be a bad trade for a nicer name, so
/// every path that cannot produce a title returns `nil` and leaves the
/// clock-based name in place.
@MainActor
public final class CalendarTitles {

    private let log = Logger(subsystem: "com.scribe.audio", category: "calendar")
    private let store = EKEventStore()

    public init() {}

    public enum Access: String, Sendable {
        case notDetermined
        case granted
        case denied
        case restricted

        public var canRead: Bool { self == .granted }
    }

    public var access: Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized, .fullAccess: return .granted
        // Write-only is what "Add Only" grants. It cannot read events, so for
        // this purpose it is a refusal, and saying so is better than trying and
        // silently getting nothing back.
        case .writeOnly: return .denied
        @unknown default: return .denied
        }
    }

    /// Asks for read access, once. Returns the resulting state rather than a
    /// bare Bool so a caller can tell refusal from restriction — a managed
    /// device the user cannot grant on deserves different wording.
    @discardableResult
    public func requestAccess() async -> Access {
        guard access == .notDetermined else { return access }
        do {
            if #available(macOS 14.0, iOS 17.0, *) {
                _ = try await store.requestFullAccessToEvents()
            } else {
                _ = try await store.requestAccess(to: .event)
            }
        } catch {
            log.error("calendar access request failed: \(error.localizedDescription, privacy: .public)")
        }
        return access
    }

    /// The title of the meeting happening at `date`, or `nil`.
    ///
    /// Never prompts. Asking for calendar access at the moment the user presses
    /// record would put a permission dialog between them and the meeting they
    /// are trying to capture, so permission is requested from settings and this
    /// simply does nothing until it has been granted.
    public func title(at date: Date) -> String? {
        guard access.canRead else { return nil }
        let events = eventSummaries(around: date)
        guard let event = CalendarNaming.bestEvent(at: date, among: events) else { return nil }
        let title = CalendarNaming.title(from: event)
        log.notice("naming recording from calendar event of \(Int(event.duration), privacy: .public)s")
        return title
    }

    /// Who was invited to the meeting that gives a recording its name.
    public func invited(at date: Date) -> [String] {
        guard access.canRead else { return [] }
        return CalendarNaming.bestEvent(at: date, among: eventSummaries(around: date))?.invited ?? []
    }

    /// When the meeting happening at `date` is scheduled to finish, or `nil`.
    ///
    /// Chosen by exactly the same rule that picks the title, so the end time a
    /// recording is judged against always belongs to the event the recording is
    /// named after. Deriving them separately would let a session called
    /// "Standup" be measured against the four-hour "Workshop" block it sits
    /// inside.
    ///
    /// A scheduled end is a statement of intent, not a fact, and nothing in
    /// this app stops a recording because of one. See `MeetingEnd`.
    public func eventEnd(at date: Date) -> Date? {
        guard access.canRead else { return nil }
        return CalendarNaming.bestEvent(at: date, among: eventSummaries(around: date))?.end
    }

    /// The next meeting to begin within some seconds, with who is invited.
    public func next(within seconds: TimeInterval, from now: Date) -> (id: String, title: String, people: [String], start: Date)? {
        guard access.canRead else { return nil }
        let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(seconds), calendars: nil)
        let event = store.events(matching: predicate).filter { event in
            !event.isAllDay && event.startDate > now && !(event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false)
        }.min { $0.startDate < $1.startDate }
        return event.map { ("\($0.eventIdentifier ?? "")-\($0.startDate.timeIntervalSince1970)", $0.title ?? "", ($0.attendees ?? []).filter { !$0.isCurrentUser }.compactMap(\.name), $0.startDate) }
    }

    /// What was in the calendar in the last day.
    public func lastDay(until now: Date = Date()) -> [CalendarEventSummary] {
        guard access.canRead else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: now.addingTimeInterval(-36 * 3_600), end: now, calendars: nil)).map(Self.summarise)
    }

    /// What the calendar has around a moment, in `ScribeCore`'s terms.
    public func eventSummaries(around date: Date) -> [CalendarEventSummary] {
        let start = date.addingTimeInterval(-CalendarNaming.lookBehind - 3_600)
        let end = date.addingTimeInterval(CalendarNaming.lookAhead + 3_600)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map(Self.summarise)
    }

    static func summarise(_ event: EKEvent) -> CalendarEventSummary {
        // An event with no attendees at all is a personal block; one where the
        // only attendee is the organiser is the same thing with an invitation
        // attached. Both are "not a meeting" for naming purposes.
        let attendees = event.attendees ?? []
        let hasOthers = attendees.count > 1
        let declined = event.attendees?.contains {
            $0.isCurrentUser && $0.participantStatus == .declined
        } ?? false
        return CalendarEventSummary(title: event.title ?? "",
                                    start: event.startDate,
                                    end: event.endDate,
                                    isAllDay: event.isAllDay,
                                    isDeclined: declined,
                                    hasOtherAttendees: hasOthers,
                                    invited: attendees.filter { !$0.isCurrentUser }.compactMap(\.name),
                                    hasCallLink: MissedMeetings.hasCallLink([event.url?.absoluteString, event.location, event.notes].compactMap(\.self)))
    }
}
