import Foundation

/// A question whose whole answer is already known, because every meeting was read for it.
///
/// "What did I promise this week?" used to go to the model, which looked at two dozen places and
/// named at most four. The findings have all of them, each with its proof, and can be ticked off.
/// As soon as the question has a subject of its own, it is not one of these.
public struct StandingQuestion: Sendable, Equatable {
    public enum About: String, Sendable { case mine, theirs, decisions, open, risks }
    public var about: About
    public var people: [String]
    public var dates: DateInterval?
    /// "What do I have to do today" is about when it is due. "What did I promise today" is not.
    public var isAboutDue = false
    /// Whether what is done belongs in the answer.
    public var includesDone = false

    private static let promising: Set<String> = ["promise", "promises", "promised", "promising", "commit", "commits", "committed", "commitment", "commitments", "wada", "waada", "wade", "vaada", "وعدہ", "وعدے", "वादा", "वादे"]
    private static let doing: Set<String> = ["do", "done", "task", "tasks", "todo", "todos", "action", "actions", "item", "items", "due", "pending", "owe", "owes", "supposed", "karna", "kaam", "کام", "काम"]
    private static let waiting: Set<String> = ["waiting", "wait", "waits", "intezar", "انتظار", "इंतज़ार"]
    private static let deciding: Set<String> = ["decide", "decides", "decided", "decision", "decisions", "faisla", "faisle", "فیصلہ", "فیصلے", "फैसला", "फ़ैसला", "फैसले"]
    private static let opening: Set<String> = ["open", "unanswered", "unresolved", "undecided", "khula"]
    private static let risky: Set<String> = ["risk", "risks", "risky", "worry", "worries", "worried", "khatra", "خطرہ", "खतरा"]
    private static let me: Set<String> = ["i", "me", "my", "mine", "main", "maine", "mujhe", "mera", "mere", "meri", "میں", "مجھے", "मैं", "मैंने", "मुझे"]
    private static let them: Set<String> = ["others", "other", "they", "them", "people", "anyone", "anybody", "somebody", "someone", "everybody", "everyone"]
    /// What may be in such a question without being a subject.
    private static let plain: Set<String> = ["what", "whats", "which", "who", "whom", "whose", "when", "is", "are", "was", "were", "am", "did", "do", "does", "have", "has", "had", "to", "the", "a", "an", "of", "for", "on", "in", "at", "by",
                                             "we", "us", "our", "you", "it", "that", "this", "there", "any", "all", "still", "yet", "so", "far", "list", "show", "tell", "give", "please", "question", "questions", "things", "thing", "something", "anything",
                                             "should", "must", "need", "needs", "ask", "make", "made", "and", "be", "been", "get", "left", "everything", "ne", "kya", "kiya", "kiye", "kia", "hai", "hain", "hum", "ko", "ki", "ke", "ka", "liye", "kaun", "mein", "abhi", "کیا", "کیے", "ہے", "ہیں", "ہم", "نے", "क्या", "किया", "है", "हैं", "हम", "ने"]

    public static func read(_ question: String, people known: [String], now: Date = Date()) -> StandingQuestion? {
        let words = EvidenceMatcher.plainWords(question), said = Set(words), scope = AskScope.read(question, people: known, now: now)
        guard !words.isEmpty, words.count <= 14 else { return nil }
        func has(_ set: Set<String>) -> Bool { !said.isDisjoint(with: set) }
        var ahead: DateInterval?, spentAhead: Set<String> = []
        if scope.dates == nil { (ahead, spentAhead) = coming(words, now: now) ?? (nil, []) }

        // Anything left over is a subject, and a list would leave it out.
        let named = Set(scope.people.flatMap { EvidenceMatcher.plainWords($0) })
        let vocabulary = [promising, doing, waiting, deciding, opening, risky, me, them, plain].reduce(Set<String>()) { $0.union($1) }
        let left = words.filter { !vocabulary.contains($0) && !named.contains($0) && !spentAhead.contains($0) }
        let dated = scope.dates == nil ? [] : Set(words).subtracting(scope.rest).subtracting(vocabulary)
        guard left.allSatisfy({ dated.contains($0) }) else { return nil }

        var question: StandingQuestion?
        if has(waiting) {
            // "Who is waiting for me" and "what am I waiting for".
            let isMe = words.firstIndex(where: me.contains).map { at in words.firstIndex(where: waiting.contains).map { at > $0 } ?? true } ?? false
            question = .init(about: isMe ? .mine : .theirs, people: scope.people)
        } else if has(["owe", "owes"]) {
            question = .init(about: said.contains("i") ? .mine : .theirs, people: scope.people)
        } else if has(promising) {
            let isMine = scope.people.isEmpty && !has(them) && (has(me) || !said.contains("who"))
            question = .init(about: isMine ? .mine : .theirs, people: scope.people, includesDone: true)
        } else if has(deciding) { question = .init(about: .decisions, people: []) } else if has(risky) { question = .init(about: .risks, people: []) } else if has(opening) { question = .init(about: .open, people: []) } else if has(doing.subtracting(["do", "done"])) || (has(me) && words.contains("do") && has(["have", "should", "must", "need"])) {
            question = .init(about: scope.people.isEmpty ? .mine : .theirs, people: scope.people, isAboutDue: true)
        }
        question?.dates = scope.dates ?? ahead
        if ahead != nil { question?.isAboutDue = true }
        // A decision of somebody's is a question about what was said.
        if !scope.people.isEmpty, question.map({ $0.about != .mine && $0.about != .theirs }) == true { return nil }
        return question
    }

    /// Times that are still to come. What was said cannot have been said then.
    private static func coming(_ words: [String], now: Date, calendar: Calendar = .current) -> (DateInterval, Set<String>)? {
        let today = calendar.startOfDay(for: now), weekday = (calendar.component(.weekday, from: today) + 5) % 7
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }
        if words.contains("tomorrow") { return (DateInterval(start: day(1), end: day(2)), ["tomorrow"]) }
        if let at = words.firstIndex(of: "next"), at + 1 < words.count, words[at + 1] == "week" { return (DateInterval(start: day(7 - weekday), end: day(14 - weekday)), ["next", "week"]) }
        return nil
    }

    // MARK: The answer

    public func promises(among all: [Promise], now: Date = Date(), calendar: Calendar = .current) -> [Promise] {
        all.filter { promise in
            guard promise.isMine == (about == .mine), includesDone || promise.isOpen else { return false }
            if !people.isEmpty {
                let owner = Set(EvidenceMatcher.plainWords(promise.owner))
                guard people.contains(where: { !Set(EvidenceMatcher.plainWords($0)).isDisjoint(with: owner) }) else { return false }
            }
            guard let dates else { return true }
            if isAboutDue {
                guard let due = promise.dueDate else { return false }
                // What is late is still to be done today, and not only tomorrow.
                return dates.contains(due) && due < dates.end || (due < dates.start && dates.start <= now)
            }
            return promise.proofs.contains { dates.contains($0.date) }
        }.sorted { ($0.dueDate ?? .distantFuture, $1.proofs.first?.date ?? .distantPast) < ($1.dueDate ?? .distantFuture, $0.proofs.first?.date ?? .distantPast) }
    }

    /// Findings of the kind that was asked for, newest meeting first.
    public func findings(among meetings: [LedgerMeeting]) -> [(meeting: LedgerMeeting, insights: [Insight])] {
        let kind: InsightKind = switch about { case .decisions: .decision; case .risks: .risk; default: .openQuestion }
        return meetings.filter { dates?.contains($0.date) ?? true }.sorted { $0.date > $1.date }.compactMap { meeting in
            let found = meeting.insights.insights.filter { $0.kind == kind && !$0.isDismissed && $0.isProminent && (includesDone || about != .open || $0.state == .open) }
            return found.isEmpty ? nil : (meeting, found)
        }
    }
}
