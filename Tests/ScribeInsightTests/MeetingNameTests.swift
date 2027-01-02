import Foundation
import ScribeCore
import Testing
@testable import ScribeInsight
@testable import ScribeMind

@Suite struct MeetingNameTests {
    private let about = "When to launch. Two tests fail, so the launch moves to Tuesday. Hosting budget. Half of the budget for hosting is used. Rishi will talk to finance."

    @Test func aGoodNameIsKept() {
        #expect(MeetingName.accepted("Moving the launch to Tuesday", from: about) == "Moving the launch to Tuesday")
        #expect(MeetingName.accepted("\"Launch and hosting budget.\"", from: about) == "Launch and hosting budget")
        #expect(MeetingName.accepted("launch date and hosting budget", from: about) == "Launch date and hosting budget")
    }

    @Test func aNameThatSaysNothingOrMadeSomethingUpIsNot() {
        #expect(MeetingName.accepted("Team Meeting", from: about) == nil)
        #expect(MeetingName.accepted("Discussion", from: about) == nil)
        #expect(MeetingName.accepted("Quarterly review with Microsoft", from: about) == nil)
        #expect(MeetingName.accepted("لانچ کی تاریخ", from: about) == nil)
        #expect(MeetingName.accepted("", from: about) == nil)
        #expect(MeetingName.accepted("The launch moves to Tuesday because two tests fail and the budget is half used so finance has to be asked", from: about) == nil)
    }

    @Test func onlyAMeetingWithoutANameGetsOne() {
        let at = Date(timeIntervalSince1970: 1_780_000_000)
        var session = Session(createdAt: at)
        #expect(session.isUnnamed)
        session.titleSource = nil
        #expect(session.isUnnamed)
        session.title = "Weekly sync"
        #expect(!session.isUnnamed)
        #expect(!Session(title: "Recording for the podcast", createdAt: at).isUnnamed)
        var calendar = Session(createdAt: at); calendar.titleSource = .calendar
        #expect(!calendar.isUnnamed)
        var typed = Session(createdAt: at); typed.titleSource = .user
        #expect(!typed.isUnnamed)
    }
}
