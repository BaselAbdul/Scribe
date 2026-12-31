import Foundation
import Testing
@testable import ScribeInsight

/// "By Friday" said on a Wednesday is a date. "Soon" is not.
@Suite("SpokenDate")
struct SpokenDateTests {

    @Test("The words for a day are found inside a sentence, in the letters they were said in", arguments: [
        ("I will send it by Friday okay", "Friday"), ("یہ کام پیر تک ہو جائے گا", "پیر"), ("let us meet on 14 January at ten", "14 January"),
        ("the day after tomorrow is fine", "day after tomorrow"), ("we will see", ""), ("kal tak kar dunga", ""),
    ])
    func finding(_ sentence: String, _ expected: String) {
        #expect(SpokenDate.phrase(in: sentence) ?? "" == expected)
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Karachi")!
        return calendar
    }()
    /// Wednesday 30 December 2026, three in the afternoon.
    static let said = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 15))!

    static func resolve(_ phrase: String, at date: Date = said) -> String? {
        SpokenDate.resolve(phrase, saidAt: date, calendar: calendar).map {
            let c = calendar.dateComponents([.year, .month, .day], from: $0)
            return "\(c.year!)-\(c.month!)-\(c.day!)"
        }
    }

    @Test("Dates people say", arguments: [
        ("today", "2026-12-30"), ("by end of day", "2026-12-30"), ("before lunch today", "2026-12-30"),
        ("tomorrow", "2026-12-31"), ("by tomorrow morning", "2026-12-31"), ("day after tomorrow", "2027-1-1"),
        ("Friday", "2027-1-1"), ("by Friday evening", "2027-1-1"), ("on Wednesday", "2027-1-6"),
        ("next Tuesday", "2027-1-5"), ("next Friday", "2027-1-8"),
        ("the 14th", "2027-1-14"), ("31 December", "2026-12-31"), ("January 14", "2027-1-14"), ("14 January 2027", "2027-1-14"),
        ("end of the week", "2027-1-1"), ("end of the month", "2026-12-31"),
        ("in two weeks", "2027-1-13"), ("in 3 days", "2027-1-2"), ("within a week", "2027-1-6"),
        ("جمعہ تک", "2027-1-1"), ("शुक्रवार तक", "2027-1-1"), ("mangalwar tak", "2027-1-5"), ("منگل کو", "2027-1-5"),
        ("آج شام کو", "2026-12-30"), ("आज ही", "2026-12-30"), ("aaj shaam", "2026-12-30"),
    ])
    func resolved(phrase: String, expected: String) {
        #expect(Self.resolve(phrase) == expected)
    }

    /// Kal is both yesterday and tomorrow, and parson is both the day before and
    /// the day after. Guessing would put a real promise on the wrong day.
    @Test("What cannot be known is not guessed", arguments: [
        "soon", "later", "ASAP", "next week sometime", "after the launch", "", "in a while",
        "کل تک", "कल", "kal tak", "پرسوں", "परसों", "parson",
        "the 45th", "30 February",
    ])
    func unresolved(phrase: String) {
        #expect(Self.resolve(phrase) == nil)
    }

    @Test("Tomorrow counts from the moment it was said, on either side of midnight")
    func midnight() {
        let before = Self.calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 23, minute: 50))!
        let after = Self.calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 0, minute: 10))!
        #expect(Self.resolve("tomorrow", at: before) == "2026-12-31")
        #expect(Self.resolve("tomorrow", at: after) == "2027-1-1")
    }
}
