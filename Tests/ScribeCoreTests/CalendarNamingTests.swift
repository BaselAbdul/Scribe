import Foundation
import Testing
@testable import ScribeCore

/// Choosing which of the four things on the calendar at 11:00 a recording is of.
///
/// Reading the calendar is the easy half. The half that decides whether this
/// feature is worth having is refusing to guess, because a confidently wrong
/// name is worse than "Recording Sep 9, 03:25" — the user will believe it.
@Suite("CalendarNaming")
struct CalendarNamingTests {

    let elevenAM = Date(timeIntervalSince1970: 1_700_000_000)

    func event(_ title: String,
               from: TimeInterval,
               to: TimeInterval,
               allDay: Bool = false,
               declined: Bool = false,
               others: Bool = true) -> CalendarEventSummary {
        CalendarEventSummary(title: title,
                             start: elevenAM.addingTimeInterval(from),
                             end: elevenAM.addingTimeInterval(to),
                             isAllDay: allDay,
                             isDeclined: declined,
                             hasOtherAttendees: others)
    }

    @Test("A recording inside a meeting takes its name")
    func namesTheMeetingItIsInside() {
        let stand = event("Engineering Stand-Up", from: -60, to: 900)
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: [stand])?.title
                == "Engineering Stand-Up")
    }

    /// People join late constantly. A recording started six minutes into a
    /// meeting is still that meeting.
    @Test("Joining late still finds the meeting")
    func joiningLate() {
        let stand = event("Stand-Up", from: -360, to: 900)
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: [stand]) != nil)
    }

    @Test("Starting a few minutes early still finds the meeting")
    func startingEarly() {
        let stand = event("Stand-Up", from: 180, to: 1_800)
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: [stand]) != nil)
    }

    /// The rule that stops a recording being named after the meeting before it.
    @Test("A meeting that ended long ago is not the answer")
    func doesNotReachBackTooFar() {
        let earlier = event("Yesterday's Sync", from: -7_200, to: -3_600)
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: [earlier]) == nil)
    }

    @Test("A meeting later today is not the answer either")
    func doesNotReachForward() {
        let later = event("Afternoon Review", from: 3_600, to: 7_200)
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: [later]) == nil)
    }

    // MARK: Refusing to guess

    @Test("An all-day event is a label on the day, not a meeting")
    func allDayIsNotAMeeting() {
        let pto = event("PTO: Sam", from: -3_600, to: 82_800, allDay: true)
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: [pto]) == nil)
    }

    @Test("A meeting the user declined is not what they are recording")
    func declinedIsNotAMeeting() {
        let allHands = event("All Hands", from: -60, to: 3_600, declined: true)
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: [allHands]) == nil)
    }

    @Test("A solo block is a note to self")
    func soloBlockIsNotAMeeting() {
        let focus = event("Focus time", from: -60, to: 3_600, others: false)
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: [focus]) == nil)
    }

    @Test("An untitled event gives no name")
    func untitledGivesNothing() {
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: [event("   ", from: -60, to: 900)])
                == nil)
    }

    @Test("An empty calendar is a perfectly good answer")
    func emptyCalendar() {
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: []) == nil)
    }

    // MARK: Choosing between several

    /// The realistic 11:00: a declined all-hands, an all-day PTO note, a solo
    /// block, and the stand-up that is actually happening.
    @Test("The real meeting is picked out of a crowded calendar")
    func picksTheRealMeeting() {
        let calendar = [
            event("PTO: Sam", from: -3_600, to: 82_800, allDay: true),
            event("All Hands", from: -300, to: 3_600, declined: true),
            event("Gym", from: -120, to: 1_800, others: false),
            event("Engineering Stand-Up", from: -60, to: 900),
        ]
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: calendar)?.title
                == "Engineering Stand-Up")
    }

    /// A 30-minute stand-up inside a 4-hour workshop block: the specific thing
    /// is what is happening, the block is the container.
    @Test("The more specific of two overlapping meetings wins")
    func shorterMeetingWins() {
        let calendar = [event("Workshop Day", from: -3_600, to: 10_800),
                        event("Stand-Up", from: -60, to: 900)]
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: calendar)?.title == "Stand-Up")
    }

    /// A meeting already under way beats one that has not started, even if the
    /// upcoming one is shorter.
    @Test("A meeting in progress beats one about to start")
    func inProgressWins() {
        let calendar = [event("Long Review", from: -600, to: 3_600),
                        event("Quick Sync", from: 240, to: 540)]
        #expect(CalendarNaming.bestEvent(at: elevenAM, among: calendar)?.title == "Long Review")
    }

    // MARK: Titles

    @Test("Titles are trimmed and flattened")
    func titlesAreTidied() {
        #expect(CalendarNaming.title(from: event("  Weekly\nSync  ", from: 0, to: 900))
                == "Weekly Sync")
    }

    /// Invitation subjects routinely carry a dial-in and an agenda, and the
    /// sessions list shows one line.
    @Test("A very long title is cut at a word boundary")
    func longTitlesAreCut() {
        let long = String(repeating: "Quarterly planning ", count: 20)
        let title = CalendarNaming.title(from: event(long, from: 0, to: 900))
        #expect(title.count <= 81)
        #expect(title.hasSuffix("…"))
        #expect(!title.contains("Quarterl…"))
    }

    @Test("A short title is left exactly alone")
    func shortTitlesUntouched() {
        #expect(CalendarNaming.title(from: event("Stand-Up", from: 0, to: 900)) == "Stand-Up")
    }

    // MARK: Never renaming over the user

    @Test("A title the user typed is never replaced")
    func userTitlesAreProtected() {
        var session = Session()
        #expect(CalendarNaming.mayRename(session))
        session.titleSource = .calendar
        #expect(CalendarNaming.mayRename(session))
        session.titleSource = .user
        #expect(!CalendarNaming.mayRename(session))
    }

    /// A caller that passes a title without saying where it came from is naming
    /// the recording deliberately, and that is exactly the case that must not
    /// be overwritten.
    @Test("An explicitly named session counts as user-named")
    func explicitTitleIsUserTitle() {
        #expect(Session(title: "Board meeting").hasUserTitle)
        #expect(!Session().hasUserTitle)
        #expect(!Session(title: "Stand-Up", titleSource: .calendar).hasUserTitle)
    }

    /// Every session written before this field existed decodes with it nil, and
    /// nil must not read as "the user typed this".
    @Test("A session from before this field is not treated as user-named")
    func legacySessionsDecodeSafely() throws {
        let json = #"{"id":"\#(UUID().uuidString)","title":"Recording Sep 9, 03:25","createdAt":0,"duration":12,"timeline":{"spans":[]},"tracks":[],"pauseCount":0,"transcript":[]}"#
        let decoder = JSONDecoder()
        let session = try decoder.decode(Session.self, from: Data(json.utf8))
        #expect(session.titleSource == nil)
        #expect(!session.hasUserTitle)
        #expect(CalendarNaming.mayRename(session))
    }
}
