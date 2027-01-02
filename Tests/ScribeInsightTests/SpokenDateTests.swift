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

    /// As people say it in a promise, in four ways of writing. Every one is right or nothing,
    /// and none is wrong.
    static let promises = """
        today=30|tonight=30|this evening=30|this afternoon=30|by end of day=30|eod=30|in an hour=30|in ten minutes=30|within the hour=30|aaj=30|aaj raat ko=30|aaj hi=30|aaj shaam tak=30|is shaam=30|آج=30|آج رات تک=30|آج ہی=30|आज रात=30|आज शाम तक=30|
        tomorrow=31|tomorrow evening=31|by tomorrow=31|first thing tomorrow=31|kal=31|kal tak=31|kal subah=31|kal shaam ko=31|کل=31|کل تک=31|کل صبح=31|कल=31|कल तक=31|कल शाम को=31|
        day after tomorrow=1|parson=1|parso tak=1|پرسوں=1|پرسوں تک=1|परसों=1|परसों सुबह=1|in two days=1|do din mein=1|دو دن میں=1|दो दिन में=1|friday=1|by friday=1|jumay ko=1|juma tak=1|jumma=1|is jumay ko=1|جمعہ=1|جمعے تک=1|शुक्रवार को=1|end of the week=1|is hafte=1|
        in three days=2|teen din mein=2|teen din baad=2|تین دن بعد=2|तीन दिन बाद=2|saturday=2|on sat=2|hafte ko=2|ہفتے کو=2|शनिवार=2|
        sunday=3|itwar ko=3|itwaar tak=3|اتوار کو=3|रविवार को=3|इतवार तक=3|
        monday=4|by mon=4|next monday=4|peer ko=4|peer tak=4|somwar=4|somwaar ko=4|پیر کو=4|پیر تک=4|सोमवार तक=4|
        tuesday=5|tue=5|mangal ko=5|mangalwaar=5|منگل تک=5|मंगलवार को=5|agle mangal=5|
        wednesday=6|budh ko=6|بدھ کو=6|बुधवार=6|in a week=6|ek hafte mein=6|ایک ہفتے میں=6|एक हफ्ते में=6|
        thursday=31|jumerat ko=31|jumeraat tak=31|جمعرات=31|गुरुवार को=31|next friday=8|end of next week=8|
        two weeks from now=0|in two weeks=13|do hafte mein=13|دو ہفتے بعد=13|दो हफ्ते में=13|the 15th=15|15 tareekh ko=15|15 تاریخ تک=15|15 तारीख को=15|15 january=15|january 15th=15|15 جنوری=15|15 जनवरी तक=15|
        next week=0|agle hafte=0|اگلے ہفتے=0|अगले हफ्ते=0|next month=0|soon=0|jaldi=0|جلد=0|baad mein=0|بعد میں=0|when I can=0|asap=0|after lunch=0|do din se=0|teen log=0|ek baar=0|the sun=0|second page=0
        """.split(whereSeparator: { $0 == "|" || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { one -> (String, Int) in let cut = one.lastIndex(of: "=")!; return (String(one[..<cut]), Int(one[one.index(after: cut)...])!) }

    @Test("A hundred and twenty ways to say when")
    func manyWays() {
        #expect(Self.promises.count >= 120)
        let wrong = Self.promises.compactMap { phrase, day -> String? in
            let got = SpokenDate.resolve(phrase, saidAt: Self.said, calendar: Self.calendar, promisedIn: "main " + phrase + " kar dunga").map { Self.calendar.component(.day, from: $0) } ?? 0
            return got == day ? nil : "\(phrase): \(got), not \(day)"
        }
        #expect(wrong.isEmpty, "\(wrong.joined(separator: "; "))")
    }

    @Test("Kal is tomorrow in a promise, unless it is about what has been")
    func yesterday() {
        func day(_ sentence: String) -> Int? { SpokenDate.resolve("kal", saidAt: Self.said, calendar: Self.calendar, promisedIn: sentence).map { Self.calendar.component(.day, from: $0) } }
        #expect(day("main kal bhej dunga") == 31)
        #expect(day("jo kal baat hui thi woh main bhej dunga") == nil)
        #expect(SpokenDate.phrase(in: "main kal tak bhej dunga", isPromise: true) == "kal" && SpokenDate.phrase(in: "kal baat hui thi", isPromise: true) == nil)
        #expect(SpokenDate.phrase(in: "main kal tak bhej dunga") == nil)
    }

    @Test("Words with no time in them are not an answer to when", arguments: [
        ("by Friday", true), ("jaldi se jaldi", true), ("after lunch", true), ("before the demo", true), ("next week", true), ("کل تک", true), ("ایک گھنٹے میں", true), ("when he comes", true),
        ("the client", false), ("to the manager", false), ("okay", false), ("the screen", false), ("کلائنٹ کو", false), ("server par", false), ("", false),
    ])
    func aboutTime(phrase: String, expected: Bool) { #expect(SpokenDate.isAboutTime(phrase) == expected) }

    @Test("A week is a week")
    func week() {
        func week(_ phrase: String) -> Int? { SpokenDate.week(phrase, saidAt: Self.said, calendar: Self.calendar).map { Self.calendar.component(.day, from: $0) } }
        #expect(week("next week") == 4 && week("sometime next week") == 4 && week("agle hafte tak") == 4 && week("اگلے ہفتے") == 4)
        #expect(week("Friday next week") == nil && week("soon") == nil)
    }

    @Test("Tomorrow counts from the moment it was said, on either side of midnight")
    func midnight() {
        let before = Self.calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 23, minute: 50))!
        let after = Self.calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 0, minute: 10))!
        #expect(Self.resolve("tomorrow", at: before) == "2026-12-31")
        #expect(Self.resolve("tomorrow", at: after) == "2027-1-1")
    }
}
