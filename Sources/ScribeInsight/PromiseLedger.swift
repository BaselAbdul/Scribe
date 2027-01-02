import Foundation
import ScribeCore

/// A meeting as the ledger needs it.
public struct LedgerMeeting: Sendable, Equatable {
    public var id: UUID
    public var title: String
    public var date: Date
    public var people: [SessionPerson]
    public var insights: MeetingInsights

    public init(id: UUID, title: String, date: Date, people: [SessionPerson], insights: MeetingInsights) {
        self.id = id
        self.title = title
        self.date = date
        self.people = people
        self.insights = insights
    }
}

/// One promise, followed across every meeting it came up in.
public struct Promise: Sendable, Equatable, Identifiable {
    public enum Status: String, Sendable { case open, moved, done, quiet }

    public struct Proof: Sendable, Equatable {
        public var sessionID: UUID
        public var title: String
        public var date: Date
        public var insightID: UUID
        public var evidence: Evidence
    }

    public var id: UUID
    public var text: String
    public var owner: String
    public var isMine: Bool
    public var duePhrase: String?
    public var dueDate: Date?
    public var status: Status
    /// Newest first.
    public var proofs: [Proof]
    /// Something said later that sounds as if it is done. Only ever a suggestion.
    public var maybeDone: Evidence?

    public init(id: UUID, text: String, owner: String, isMine: Bool, duePhrase: String?, dueDate: Date?, status: Status,
                proofs: [Proof], maybeDone: Evidence?) {
        self.id = id
        self.text = text
        self.owner = owner
        self.isMine = isMine
        self.duePhrase = duePhrase
        self.dueDate = dueDate
        self.status = status
        self.proofs = proofs
        self.maybeDone = maybeDone
    }

    public var isOpen: Bool { status != .done }
}

/// Two findings the user said are not the same promise.
public struct PromiseLink: Codable, Sendable, Hashable {
    var a: UUID, b: UUID
    public init(_ one: UUID, _ other: UUID) {
        (a, b) = one.uuidString < other.uuidString ? (one, other) : (other, one)
    }
}

/// Follows promises from one meeting to the next.
///
/// Worked out afresh from the meetings each time rather than stored, so it can never
/// disagree with them, and deleting a meeting deletes exactly what it proved.
public enum PromiseLedger {

    static let quietAfter = 3

    public static func build(from meetings: [LedgerMeeting], apart: Set<PromiseLink> = []) -> [Promise] {
        let meetings = meetings.sorted { $0.date < $1.date }
        var threads: [(promise: Promise, words: Set<String>, insights: [UUID], people: Set<String>, last: Int)] = []
        // Which threads have a word in them. Comparing every promise with every other one
        // took seconds with a year of meetings.
        var places: [String: [Int]] = [:]
        func note(_ words: Set<String>, at index: Int) { for word in words where places[word]?.last != index { places[word, default: []].append(index) } }
        /// Newest first.
        func like(_ words: Set<String>) -> [Int] {
            var shared: [Int: Int] = [:]
            for word in words { for index in places[word] ?? [] { shared[index, default: 0] += 1 } }
            return shared.filter { $0.value >= 2 && isSame(threads[$0.key].words, words) }.keys.sorted(by: >)
        }

        for (position, meeting) in meetings.enumerated() {
            let names = Dictionary(meeting.people.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let present = Set(meeting.people.filter { !$0.isUser }.compactMap { $0.name?.lowercased() })
            for insight in meeting.insights.insights where insight.kind == .commitment && !insight.isDismissed && insight.isProminent {
                let owner = insight.ownerID.map { names[$0]?.displayName ?? SessionPerson(id: $0).displayName }
                let isMine = insight.ownerID.map { names[$0]?.isUser ?? ($0 == SessionPerson.userID) } ?? false
                // "Speaker 2" is somebody else in every meeting, so only a name can be
                // followed from one to the next.
                let isKnown = isMine || insight.ownerID.flatMap { names[$0]?.name } != nil
                let proofs = insight.evidence.map { Promise.Proof(sessionID: meeting.id, title: meeting.title, date: meeting.date, insightID: insight.id, evidence: $0) }
                let words = about(insight.text)
                let match = like(words).first { index in
                    let thread = threads[index]
                    return isKnown && thread.promise.owner == owner && thread.last < position
                        && !thread.insights.contains { apart.contains(PromiseLink($0, insight.id)) }
                        // Promised again after it was done is a new promise.
                        && !(thread.promise.status == .done && insight.state != .done)
                }
                if let match {
                    var promise = threads[match].promise
                    if insight.state == .done { promise.status = .done } else if let date = insight.dueDate, date != promise.dueDate {
                        if promise.dueDate != nil || promise.duePhrase != nil { promise.status = .moved }
                    }
                    if insight.duePhrase != nil || insight.dueDate != nil {
                        promise.duePhrase = insight.duePhrase
                        promise.dueDate = insight.dueDate
                    }
                    promise.text = insight.text
                    promise.proofs = proofs + promise.proofs
                    threads[match] = (promise, words, threads[match].insights + [insight.id], threads[match].people.union(present), position)
                    note(words, at: match)
                } else {
                    threads.append((Promise(id: insight.id, text: insight.text, owner: owner ?? "Nobody yet", isMine: isMine, duePhrase: insight.duePhrase,
                                            dueDate: insight.dueDate, status: insight.state == .done ? .done : .open, proofs: proofs, maybeDone: nil),
                                    words, [insight.id], present, position))
                    note(words, at: threads.count - 1)
                }
            }
            // Something that sounds finished is pointed out, and left to the user.
            for insight in meeting.insights.insights where insight.kind != .commitment && !insight.isDismissed && soundsDone(insight.text) {
                for index in like(about(insight.text)) where threads[index].last < position && threads[index].promise.isOpen {
                    threads[index].promise.maybeDone = insight.evidence.first
                }
            }
        }
        return threads.map { thread in
            var promise = thread.promise
            if promise.status != .done, promise.dueDate == nil, !thread.people.isEmpty {
                let since = meetings.dropFirst(thread.last + 1).filter { meeting in
                    !thread.people.isDisjoint(with: meeting.people.compactMap { $0.name?.lowercased() })
                }
                if since.count >= quietAfter { promise.status = .quiet }
            }
            return promise
        }.sorted { a, b in
            if a.isOpen != b.isOpen { return a.isOpen }
            switch (a.dueDate, b.dueDate) {
            case let (one?, other?) where one != other: return one < other
            case (.some, nil): return true
            case (nil, .some): return false
            default: return (a.proofs.first?.date ?? .distantPast) > (b.proofs.first?.date ?? .distantPast)
            }
        }
    }

    /// Whether two wordings are the same thing to do. Strict, because a promise that
    /// is swallowed by another one is lost.
    private static func isSame(_ one: Set<String>, _ other: Set<String>) -> Bool {
        let shared = one.intersection(other).count
        return shared >= 2 && Double(shared) >= 0.75 * Double(min(one.count, other.count))
    }

    private static func about(_ text: String) -> Set<String> { InsightMerger.words(text).subtracting(doing) }

    private static func soundsDone(_ text: String) -> Bool {
        !doing.isDisjoint(with: EvidenceMatcher.plainWords(text)) && !EvidenceMatcher.plainWords(text).contains { ["not", "yet", "will", "should"].contains($0) }
    }

    /// The tense of a promise and of keeping it, which are not what it is about.
    private static let doing: Set<String> = ["sent", "done", "finished", "completed", "shipped", "paid", "fixed", "resolved", "delivered", "submitted",
                                             "send", "finish", "complete", "you", "your"]
}
