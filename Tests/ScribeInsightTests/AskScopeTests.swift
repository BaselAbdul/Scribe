import Foundation
import Testing
@testable import ScribeInsight

/// Time and people in a question are read by code, which does not get them wrong.
@Suite("AskScope")
struct AskScopeTests {
    static let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Karachi")!; c.firstWeekday = 2; return c }()
    /// Wednesday 30 December 2026, three in the afternoon.
    static let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 15))!

    static func days(_ question: String) -> String? {
        AskScope.read(question, people: [], now: now, calendar: calendar).dates.map { range in
            let f = Date.FormatStyle(timeZone: calendar.timeZone).month(.defaultDigits).day()
            _ = f
            func d(_ date: Date) -> String { let c = calendar.dateComponents([.month, .day], from: date); return "\(c.month!)/\(c.day!)" }
            return d(range.start) + "-" + d(range.end.addingTimeInterval(-1))
        }
    }

    @Test("When", arguments: [
        ("What did Rishi say about pricing last month?", "11/1-11/30"), ("what did we decide this week", "12/28-12/30"), ("what did I promise last week?", "12/21-12/27"),
        ("what happened yesterday", "12/29-12/29"), ("what did I promise today", "12/30-12/30"), ("who called on Monday", "12/28-12/28"), ("what was said on Friday", "12/25-12/25"),
        ("what did we decide in September", "9/1-9/30"), ("anything in the last 3 days?", "12/27-12/30"), ("in the last two weeks", "12/16-12/30"), ("the meeting on 14 December", "12/14-12/14"),
        ("what did we discuss this month", "12/1-12/30"), ("pichle hafte kya decide hua", "12/21-12/27"), ("kal kya baat hui thi", "12/29-12/29"), ("پچھلے مہینے کیا طے ہوا", "11/1-11/30"), ("पिछले हफ्ते क्या हुआ", "12/21-12/27"),
        ("what is due tomorrow", nil), ("what is the budget", nil), ("who may help", nil), ("did we march on", nil),
    ] as [(String, String?)])
    func when(question: String, expected: String?) { #expect(Self.days(question) == expected) }

    @Test("Who, by any part of a name, and the words that are left to look for")
    func who() {
        let scope = AskScope.read("What did Rishi say about pricing last month?", people: ["Rishi Mehta", "Sana Khan"], now: Self.now, calendar: Self.calendar)
        #expect(scope.people == ["Rishi Mehta"] && scope.rest == ["pricing"])
        #expect(AskScope.read("what about sana and Rishi", people: ["Rishi Mehta", "Sana Khan"], now: Self.now).people == ["Rishi Mehta", "Sana Khan"])
        #expect(AskScope.read("is the mehtab project done", people: ["Rishi Mehta"], now: Self.now).people.isEmpty)
    }

    @Test("A question that leans on the one before needs it", arguments: [("and what did we decide then?", true), ("who said that", true), ("why?", true), ("what about the second one", true), ("What is the hosting budget for the new server?", false)])
    func leans(question: String, expected: Bool) { #expect(AskScope.leansOnEarlier(question) == expected) }
}
