import Foundation

/// Who and when in a question, read by code.
///
/// A model asked to search "last month" looks for those words. Nobody says them in the
/// meeting that is meant.
public struct AskScope: Sendable, Equatable {
    public var people: [String] = []
    public var dates: DateInterval?
    /// The words of the question that are about its subject.
    public var rest: [String] = []

    public init() {}

    public static func read(_ question: String, people known: [String], now: Date = Date(), calendar: Calendar = .current) -> AskScope {
        var scope = AskScope()
        let words = EvidenceMatcher.plainWords(question), text = " " + words.joined(separator: " ") + " "
        var used: Set<String> = []
        for name in known {
            let parts = EvidenceMatcher.plainWords(name).filter { $0.count > 2 }, said = parts.filter(words.contains)
            if !said.isEmpty { scope.people.append(name); used.formUnion(said) }
        }
        if let (dates, spent) = dates(words, text, now: now, calendar: calendar) { scope.dates = dates; used.formUnion(spent) }
        scope.rest = words.filter { !used.contains($0) && $0.count > 2 && !empty.contains($0) }
        return scope
    }

    private static let empty: Set<String> = Set("""
        what did say said says about the and who how when where why which was were are our we you your they them their for with from that this these those have has had does can could would should tell told
        talk talked discuss discussed mention mentioned meeting meetings anything something there any all
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static func dates(_ words: [String], _ text: String, now: Date, calendar: Calendar) -> (DateInterval, Set<String>)? {
        let today = calendar.startOfDay(for: now), end = calendar.date(byAdding: .day, value: 1, to: today)!
        func has(_ phrases: String...) -> [String]? { phrases.map { EvidenceMatcher.plainWords($0) }.first { text.contains(" " + $0.joined(separator: " ") + " ") } }
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }
        func one(_ date: Date) -> DateInterval { DateInterval(start: date, end: calendar.date(byAdding: .day, value: 1, to: date)!) }
        // Monday first, whatever the Mac's calendar says.
        let weekday = (calendar.component(.weekday, from: today) + 5) % 7

        if let said = has("last week", "pichle hafte", "pichlay hafte", "پچھلے ہفتے", "पिछले हफ्ते", "पिछले हफ़्ते") { return (DateInterval(start: day(-weekday - 7), end: day(-weekday)), Set(said)) }
        if let said = has("this week", "is hafte", "اس ہفتے", "इस हफ्ते", "इस हफ़्ते") { return (DateInterval(start: day(-weekday), end: end), Set(said)) }
        if let month = calendar.dateInterval(of: .month, for: now) {
            if let said = has("last month", "pichle mahine", "pichlay mahine", "پچھلے مہینے", "पिछले महीने"), let before = calendar.dateInterval(of: .month, for: month.start.addingTimeInterval(-1)) { return (before, Set(said)) }
            if let said = has("this month", "is mahine", "اس مہینے", "इस महीने") { return (DateInterval(start: month.start, end: end), Set(said)) }
        }
        if let said = has("day before yesterday") { return (one(day(-2)), Set(said)) }
        // About what has been, kal is yesterday.
        if let said = has("yesterday", "kal", "کل", "कल") { return (one(day(-1)), Set(said)) }
        if let said = has("today", "aaj", "آج", "आज") { return (one(today), Set(said)) }
        if let at = words.firstIndex(where: { ["last", "past"].contains($0) }), at + 2 < words.count, let count = Int(words[at + 1]) ?? numbers[words[at + 1]] {
            let days: [String: Int] = ["day": 1, "days": 1, "week": 7, "weeks": 7, "month": 30, "months": 30]
            if let each = days[words[at + 2]] { return (DateInterval(start: day(-count * each), end: end), Set(words[at...(at + 2)])) }
        }
        // A day of the week is the last one there was. A date is the last one, too.
        for (index, word) in words.enumerated() where index > 0 {
            let before = words[index - 1]
            if let number = weekdays.firstIndex(of: word), ["on", "last", "this"].contains(before) { let back = (weekday - number + 7) % 7; return (one(day(-(back == 0 && before == "last" ? 7 : back))), [before, word]) }
            guard let month = months.firstIndex(of: word) else { continue }
            let number = Int(before) ?? (index + 1 < words.count ? Int(words[index + 1]) : nil)
            guard number != nil || ["in", "since", "during", "last"].contains(before) else { continue }
            var parts = calendar.dateComponents([.year], from: now)
            parts.month = month + 1
            parts.day = number ?? 1
            guard (1...31).contains(parts.day!), var start = calendar.date(from: parts) else { continue }
            if start > now { start = calendar.date(byAdding: .year, value: -1, to: start)! }
            let spent: Set<String> = [before, word]
            if number != nil { return (one(start), spent.union(number.map { [String($0)] } ?? [])) }
            if let whole = calendar.dateInterval(of: .month, for: start) { return (before == "since" ? DateInterval(start: whole.start, end: end) : whole, spent) }
        }
        return nil
    }

    private static let numbers = ["two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "ten": 10, "few": 4, "couple": 2]
    private static let weekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    /// "And what did we decide then?" says nothing without the question before it.
    public static func leansOnEarlier(_ question: String) -> Bool {
        let words = EvidenceMatcher.plainWords(question)
        if words.count <= 3 { return true }
        if ["and", "but", "then", "so", "aur", "phir", "اور", "پھر", "और", "फिर"].contains(words[0]) { return true }
        if words.starts(with: ["what", "about"]) || words.starts(with: ["how", "about"]) { return true }
        return !Set(words).isDisjoint(with: ["that", "it", "they", "them", "he", "she", "him", "her", "his", "those", "these", "then", "there"])
    }
}
