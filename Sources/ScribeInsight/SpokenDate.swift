import Foundation

/// Turns what somebody said about when into a day.
///
/// Done here rather than by the model, because models are confident and wrong about
/// dates, and a promise on the wrong day is worse than one with no day. Whatever
/// cannot be known gives `nil`, and the words themselves are shown instead.
public enum SpokenDate {

    /// - Parameter saidAt: when the words were spoken. "Tomorrow" means nothing
    ///   without it.
    /// - Parameter sentence: the promise it was part of. "Kal" is yesterday as well as
    ///   tomorrow, but nobody promises for yesterday.
    public static func resolve(_ phrase: String, saidAt: Date, calendar: Calendar = .current, promisedIn sentence: String? = nil) -> Date? {
        let words = EvidenceMatcher.words(phrase).map(\.plain)
        return resolve(Words(all: words, range: words.indices, isWholePhrase: true, isPromise: sentence.map { !isPast(words, in: EvidenceMatcher.plainWords($0)) } ?? false), saidAt: saidAt, calendar: calendar)
    }

    /// "What was discussed kal": a word for the past shortly after it.
    private static func isPast(_ phrase: [String], in sentence: [String]) -> Bool {
        guard let at = sentence.firstIndex(where: { (tomorrow.contains($0) || afterTomorrow.contains($0)) && phrase.contains($0) }) else { return false }
        return sentence[(at + 1)...].prefix(4).contains(where: past.contains)
    }
    private static func set(_ words: String) -> Set<String> { Set(EvidenceMatcher.plainWords(words)) }
    private static let tomorrow = set("kal کل कल"), afterTomorrow = set("parson parso parsoon پرسوں परसों")
    private static let past = set("tha thi the hua hui hue gaya gayi gaye تھا تھی تھے ہوا ہوئی ہوئے گیا گئی گئے था थी थे हुआ हुई हुए गया गई गए")

    /// Whether some words say anything about when. A model asked for a time sometimes answers
    /// with whatever stood next to the promise.
    public static func isAboutTime(_ phrase: String) -> Bool {
        let words = EvidenceMatcher.plainWords(phrase)
        return words.contains { weekdays[$0] != nil || months[$0] != nil || times.contains($0) || $0.contains(where: \.isNumber) } || words.contains(where: tomorrow.union(afterTomorrow).contains)
    }
    private static let times = set("""
        today tonight tomorrow yesterday day days week weeks month months year years quarter hour hours minute minutes morning afternoon evening night noon lunch dinner breakfast weekend eod asap soon later now
        before after until till when once first immediately shortly end beginning start eventually
        aaj din dino hafta hafte hafton mahina mahine saal ghanta ghante minat subah shaam sham raat dopahar jaldi baad pehle pahle abhi jab akhir eid ramzan tareekh tarikh
        آج دن دنوں ہفتہ ہفتے ہفتوں مہینہ مہینے سال گھنٹہ گھنٹے منٹ صبح شام رات دوپہر جلد جلدی بعد پہلے ابھی جب آخر عید تاریخ
        आज दिन दिनों हफ्ता हफ़्ता हफ्ते हफ़्ते महीना महीने साल घंटा घंटे मिनट सुबह शाम रात दोपहर जल्द जल्दी बाद पहले अभी जब आखिर आख़िर ईद तारीख तारीख़
        """)

    /// The Monday of the week that is meant, when somebody says a week and no day in it.
    public static func week(_ phrase: String, saidAt: Date, calendar: Calendar = .current) -> Date? {
        let words = EvidenceMatcher.plainWords(phrase), text = " " + words.joined(separator: " ") + " "
        guard nextWeek.contains(where: text.contains), resolve(phrase, saidAt: saidAt, calendar: calendar) == nil else { return nil }
        let today = calendar.startOfDay(for: saidAt), now = (calendar.component(.weekday, from: today) + 5) % 7
        return calendar.date(byAdding: .day, value: 7 - now, to: today)
    }
    private static let nextWeek = ["next week", "agle hafte", "aglay hafte", "اگلے ہفتے", "अगले हफ्ते", "अगले हफ़्ते"].map { " " + EvidenceMatcher.plainWords($0).joined(separator: " ") + " " }

    /// Some words, and the sentence they are in, because "sun" is a day in "by Sun" and not
    /// in "the sun".
    private struct Words {
        var all: [String]
        var range: Range<Int>
        /// Somebody gave these words as the answer to "when?", so a lone "Sun" is a day.
        var isWholePhrase = false
        /// Part of a promise, so "kal" is tomorrow.
        var isPromise = false

        var inside: ArraySlice<String> { all[range] }
        func at(_ index: Int) -> String? { all.indices.contains(index) ? all[index] : nil }

        func isDay(_ index: Int) -> Bool {
            let word = all[index]
            if weeks.contains(word) { return at(index + 1).map(["ko", "کو", "को"].contains) == true }
            guard doubtful.contains(word) else { return true }
            return isWholePhrase && range.count == 1 || at(index - 1).map(before.contains) == true || at(index + 1).map(after.contains) == true
        }

        /// "The 14th", and not "the 2nd draft".
        func isDate(_ index: Int) -> Bool {
            if isWholePhrase, range.allSatisfy({ $0 == index || before.contains(all[$0]) || after.contains(all[$0]) || ["the", "of", "month", "date"].contains(all[$0]) }) { return true }
            guard at(index + 1).map({ after.contains($0) || goesOn.contains($0) || dateWords.contains($0) }) ?? true else { return false }
            if at(index + 1).map(dateWords.contains) == true { return true }
            return at(index - (at(index - 1) == "the" ? 2 : 1)).map(before.contains) == true || at(index + 1).map(["ko", "کو", "को", "tak", "تک", "तक"].contains) == true
        }
    }

    private static let doubtful: Set<String> = ["peer", "sun", "sat", "mon", "wed"]
    /// A week and Saturday are one word, and it is Saturday only in "on Saturday".
    private static let weeks = Set(["hafta", "hafte", "ہفتہ", "ہفتے"].map { EvidenceMatcher.plainWords($0)[0] })
    private static let before: Set<String> = ["on", "by", "next", "this", "until", "till", "before", "from", "agle", "agla"]
    private static let after = Set(["ko", "tak", "morning", "afternoon", "evening", "night", "subah", "shaam", "کو", "تک", "को", "तक"].map { EvidenceMatcher.plainWords($0)[0] })
    private static let goesOn: Set<String> = ["of", "and", "or", "so", "but", "we", "i", "you", "because", "if", "then", "at", "in", "for", "please", "okay", "is", "works", "maybe", "instead"]

    private static func resolve(_ place: Words, saidAt: Date, calendar: Calendar) -> Date? {
        let words = Array(place.inside)
        guard !words.isEmpty else { return nil }
        let text = " " + words.joined(separator: " ") + " "
        let today = calendar.startOfDay(for: saidAt)
        func says(_ options: String...) -> Bool { options.contains { text.contains(" \($0) ") } }
        func day(_ offset: Int) -> Date? { calendar.date(byAdding: .day, value: offset, to: today) }

        if let named = named(place, after: today, calendar: calendar) { return named.date }

        if let weekday = place.range.lazy.filter({ weekdays[place.all[$0]] != nil && place.isDay($0) }).compactMap({ weekdays[place.all[$0]] }).first {
            // Monday first, which is how people mean "this week".
            let now = (calendar.component(.weekday, from: today) + 5) % 7
            if says("next", "agle", "agla", "aglay", "اگلے", "अगले") { return day(7 - now + weekday) }
            return day((weekday - now + 6) % 7 + 1)
        }
        if says("day after tomorrow") { return day(2) }
        if says("tomorrow") { return day(1) }
        if place.isPromise, words.contains(where: afterTomorrow.contains) { return day(2) }
        if place.isPromise, words.contains(where: tomorrow.contains) { return day(1) }
        if says("today", "tonight", "aaj", "آج", "आज", "end of day", "end of the day", "eod", "this evening", "this afternoon", "this morning", "is shaam", "is sham", "within the hour") { return today }
        if says("end of next week", "end of the next week") {
            let now = (calendar.component(.weekday, from: today) + 5) % 7
            return day(11 - now)
        }
        if says("end of the week", "end of week", "this week", "is hafte", "اس ہفتے", "इस हफ्ते") {
            let now = (calendar.component(.weekday, from: today) + 5) % 7
            return day(now <= 4 ? 4 - now : 11 - now)
        }
        if says("end of the month", "end of month") {
            return calendar.dateInterval(of: .month, for: today).flatMap {
                calendar.date(byAdding: .day, value: -1, to: $0.end)
            }
        }
        if let (count, unit) = amount(words), says("in", "within") || place.range.contains(where: { within.contains(place.all[$0]) }) {
            // "In an hour" can be tomorrow, late at night.
            return unit == .minute ? calendar.startOfDay(for: saidAt.addingTimeInterval(Double(count) * 60)) : calendar.date(byAdding: unit, value: count, to: today)
        }
        // Kal by itself, parson, soon, later, next week. Each could be more than one day.
        return nil
    }

    /// "Do din mein", "تین دن بعد". Not "se", which is since.
    private static let within = set("mein mai me baad andar میں بعد اندر में बाद अंदर")

    /// The first words in a sentence that name a day, exactly as they were said.
    public static func phrase(in sentence: String, isPromise: Bool = false) -> String? {
        let words = EvidenceMatcher.words(sentence), plain = words.map(\.plain)
        // Any fixed day will do. This only asks whether the words name one.
        let day = Date(timeIntervalSinceReferenceDate: 0)
        func date(_ range: Range<Int>) -> Date? { range.isEmpty ? nil : resolve(Words(all: plain, range: range, isPromise: isPromise && !isPast(Array(plain[range]), in: plain)), saidAt: day, calendar: .current) }
        for start in words.indices {
            for length in [4, 3, 2, 1] where start + length <= words.count {
                guard let found = date(start..<start + length) else { continue }
                // The shortest that means the same, so "14 January" and not "on 14 January
                // at".
                if length > 1, date(start + 1..<start + length) == found { break }
                if length > 1, date(start..<start + length - 1) == found { continue }
                return String(sentence[words[start].range.lowerBound..<words[start + length - 1].range.upperBound])
            }
        }
        return nil
    }

    /// "14 January", "January 14", "the 14th". `nil` when no such day is named, and
    /// a `nil` date when one is named that does not exist.
    private static func named(_ place: Words, after today: Date, calendar: Calendar) -> (date: Date?, Void)? {
        var number: Int?, month: Int?, year: Int?
        func value(_ index: Int) -> (number: Int, isOrdinal: Bool)? {
            guard place.range.contains(index) else { return nil }
            let word = place.all[index]
            // "15 tareekh" is the 15th.
            if let value = Int(word) { return (value, place.at(index + 1).map(dateWords.contains) == true) }
            return ["st", "nd", "rd", "th"].first(where: word.hasSuffix).flatMap { Int(word.dropLast($0.count)) }.map { ($0, true) }
        }
        for index in place.range {
            if let found = months[place.all[index]] {
                // Beside each other, or with an "of" between. "It may take 2 weeks" has both
                // and is not a day in May.
                guard let near = value(index - 1) ?? (place.at(index - 1) == "of" ? value(index - 2) : nil) ?? value(index + 1) else { continue }
                (month, number) = (found, near.number)
            } else if let one = value(index), !one.isOrdinal, (2000...2100).contains(one.number) { year = one.number }
        }
        if month == nil { number = place.range.first { value($0)?.isOrdinal == true && place.isDate($0) }.flatMap { value($0)?.number } }
        guard let number else { return nil }
        guard (1...31).contains(number) else { return (nil, ()) }
        func date(_ year: Int, _ month: Int) -> Date? {
            let parts = DateComponents(year: year, month: month, day: number)
            guard let date = calendar.date(from: parts), calendar.component(.day, from: date) == number,
                  calendar.component(.month, from: date) == month else { return nil }
            return date
        }
        let now = calendar.dateComponents([.year, .month], from: today)
        guard let thisYear = now.year, let thisMonth = now.month else { return (nil, ()) }
        if let month {
            if let year { return (date(year, month), ()) }
            let soonest = date(thisYear, month)
            return (soonest.map { $0 >= today } == true ? soonest : date(thisYear + 1, month), ())
        }
        // The next month that has such a day.
        for ahead in 0...2 {
            let index = thisMonth - 1 + ahead
            if let found = date(thisYear + index / 12, index % 12 + 1), found >= today { return (found, ()) }
        }
        return (nil, ())
    }

    private static let dateWords = set("tareekh tarikh tareek تاریخ तारीख तारीख़")

    private static func amount(_ words: [String]) -> (Int, Calendar.Component)? {
        for (index, word) in words.enumerated() {
            let unit: (Calendar.Component, Int)? = switch word {
            case "day", "days": (.day, 1)
            case "week", "weeks": (.day, 7)
            case "month", "months": (.month, 1)
            case "minute", "minutes": (.minute, 1)
            case "hour", "hours": (.minute, 60)
            case _ where dayWords.contains(word): (.day, 1)
            case _ where weekWords.contains(word): (.day, 7)
            case _ where monthWords.contains(word): (.month, 1)
            default: nil
            }
            guard let unit, index > 0, let count = Int(words[index - 1]) ?? counts[words[index - 1]], (0...366).contains(count) else { continue }
            return (count * unit.1, unit.0)
        }
        return nil
    }

    private static let dayWords = set("din دن दिन"), weekWords = set("hafte hafta ہفتے ہفتہ हफ्ते हफ़्ते"), monthWords = set("mahine mahina مہینے مہینہ महीने")
    private static let counts: [String: Int] = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "ten": 10, "twenty": 20, "thirty": 30]
        .merging(table(["", "ek ایک एक", "do دو दो", "teen تین तीन", "char chaar چار चार", "paanch panch پانچ पांच पाँच", "che chay چھ छह", "saat سات सात"]).filter { $0.value > 0 }) { a, _ in a }

    /// Monday is 0.
    private static let weekdays: [String: Int] = table([
        "monday mon somwar somwaar somvar peer پیر سوموار सोमवार", "tuesday tue tues mangal mangalwar mangalwaar mangalvar منگل منگلوار मंगलवार मंगल",
        "wednesday wed budh budhwar budhwaar budhvar بدھ بدھوار बुधवार", "thursday thu thurs jumerat jumeraat jumaraat jumayrat guruwar guruvar جمعرات गुरुवार बृहस्पतिवार",
        "friday fri juma jumma jumay jume jummay جمعے shukrawar shukravar shukrwar جمعہ शुक्रवार", "saturday sat hafta hafte shaniwar shanivar ہفتہ ہفتے सनिवार शनिवार",
        "sunday sun itwar itwaar raviwar ravivar اتوار रविवार इतवार",
    ])

    private static let months: [String: Int] = table([
        "january jan جنوری जनवरी", "february feb فروری फ़रवरी फरवरी", "march مارچ मार्च", "april apr اپریل अप्रैल", "may مئی मई",
        "june jun جون जून", "july jul جولائی जुलाई", "august aug اگست अगस्त", "september sep sept ستمبر सितंबर सितम्बर",
        "october oct اکتوبر अक्टूबर", "november nov نومبر नवंबर नवम्बर", "december dec دسمبر दिसंबर दिसम्बर",
    ]).mapValues { $0 + 1 }

    private static func table(_ rows: [String]) -> [String: Int] {
        var table: [String: Int] = [:]
        for (index, row) in rows.enumerated() {
            for (word, _) in EvidenceMatcher.words(row) { table[word] = index }
        }
        return table
    }
}
