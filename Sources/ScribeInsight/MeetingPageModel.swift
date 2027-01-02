import Foundation
import ScribeCore

/// What a meeting's page shows, decided apart from how it looks.
public struct MeetingPageModel: Sendable, Equatable {

    public enum Stage: Sendable, Equatable {
        case noTranscript
        case notRead
        case waiting
        case reading(fraction: Double, label: String)
        case failed(String)
        /// Read, and the transcript has changed since.
        case outOfDate
        /// Read, and nothing that was noticed could be proved.
        case unproven(Int)
        case ready

        public var sentence: String {
            switch self {
            case .noTranscript: "This recording has no transcript yet, so there is nothing to read."
            case .notRead: "Scribe can read this meeting on your Mac and tell you what was decided, who promised what, and what is still open."
            case .waiting: "This meeting is next in line."
            case .reading(_, let label): label
            case .failed(let why): why
            case .outOfDate: "The transcript has changed since this was written."
            case .unproven(let count): MeetingInsights.unproven(count)
            case .ready: "Every line here was checked against what was said."
            }
        }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var insight: Insight
        /// For a promise: who made it. `nil` for everything else.
        public var owner: String?
        /// For a promise: when it is due, with the words that were used.
        public var when: String?
        public var id: UUID { insight.id }
    }

    public struct Section: Sendable, Equatable, Identifiable {
        public var title: String
        public var symbol: String
        public var rows: [Row]
        public var id: String { title }

        static let fold = 7
        public var shown: Int { min(rows.count, Self.fold) }
        public var foldedTitle: String? { rows.count > Self.fold ? "Show \(rows.count - Self.fold) more" : nil }
    }

    public var stage: Stage
    public var brief: [BriefLine]
    public var sections: [Section]
    /// What the second opinion put aside. Closed until somebody opens it.
    public var folds: [Section] = []
    public var outline: [Outline.Part] = []
    public var alsoDiscussed: [String]
    public var coverage: [CoverageSpan]

    public static func make(session: Session, insights: MeetingInsights?, stage: Stage?, fingerprint: String? = nil) -> MeetingPageModel {
        let hasText = session.transcript.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let insights else {
            return MeetingPageModel(stage: stage ?? (hasText ? .notRead : .noTranscript), brief: [], sections: [], alsoDiscussed: [], coverage: [])
        }
        let isCurrent = insights.transcriptFingerprint == fingerprint ?? TranscriptIndex.fingerprint(of: session.transcript)
        let people = session.people ?? []
        let isMine: (Insight) -> Bool = { insight in people.first { $0.id == insight.ownerID }?.isUser == true || insight.ownerID == SessionPerson.userID }
        let groups: [(String, String, (Insight) -> Bool)] = [
            ("You promised", "person.crop.circle.badge.checkmark", { $0.kind == .commitment && isMine($0) }),
            ("Others promised", "person.2", { $0.kind == .commitment && !isMine($0) }),
            ("Decided", "checkmark.seal", { $0.kind == .decision }),
            ("Open questions", "questionmark.bubble", { $0.kind == .openQuestion }),
            ("Risks", "exclamationmark.triangle", { $0.kind == .risk }),
            ("Disagreements", "arrow.left.arrow.right", { $0.kind == .disagreement }),
            ("Worth knowing", "number", { $0.kind == .keyFact }),
            ("Ideas", "lightbulb", { $0.kind == .idea }),
        ]
        let sections = groups.compactMap { title, symbol, belongs -> Section? in
            let rows = insights.insights.filter { !$0.isDismissed && $0.isProminent && belongs($0) }.sorted(by: before).map { row($0, people: people, saidOn: session.createdAt) }
            return rows.isEmpty ? nil : Section(title: title, symbol: symbol, rows: rows)
        }
        let folds = [("Smaller things", "ellipsis.circle", Verdict.trivial), ("Not sure Scribe heard these right", "ear.trianglebadge.exclamationmark", .misheard)].compactMap { title, symbol, verdict -> Section? in
            let rows = insights.insights.filter { !$0.isDismissed && $0.verdict == verdict }.sorted { $0.firstHeard < $1.firstHeard }.map { row($0, people: people, saidOn: session.createdAt) }
            return rows.isEmpty ? nil : Section(title: title, symbol: symbol, rows: rows)
        }
        var settled = isCurrent ? Stage.ready : .outOfDate
        if isCurrent, insights.insights.isEmpty, let count = insights.refused, count > 0 { settled = .unproven(count) }
        // Said once, by the card that offers to look again.
        let isUnproven = if case .unproven = stage ?? settled { true } else { false }
        return MeetingPageModel(stage: stage ?? settled, brief: isUnproven ? [] : insights.brief, sections: sections, folds: folds,
                                outline: insights.outline?.parts ?? [], alsoDiscussed: insights.alsoDiscussed, coverage: insights.coverage)
    }

    private static func before(_ a: Insight, _ b: Insight) -> Bool {
        if (a.state == .done) != (b.state == .done) { return b.state == .done }
        switch (a.dueDate, b.dueDate) {
        case let (one?, other?) where one != other: return one < other
        case (.some, nil): return true
        case (nil, .some): return false
        default: return a.firstHeard < b.firstHeard
        }
    }

    public static func row(_ insight: Insight, people: [SessionPerson], saidOn day: Date? = nil) -> Row {
        guard insight.kind == .commitment else { return Row(insight: insight) }
        return Row(insight: insight, owner: insight.ownerID.map { id in people.first { $0.id == id }?.displayName ?? SessionPerson(id: id).displayName } ?? "Nobody took this on",
                   when: when(insight.dueDate, phrase: insight.duePhrase, saidOn: day))
    }

    /// A day is always shown with the words it was worked out from, so that a wrong
    /// one is easy to spot.
    public static func when(_ date: Date?, phrase: String?, saidOn day: Date? = nil) -> String {
        // "Next week" is a week, and no day of it was promised.
        if date == nil, let phrase, let day, let monday = SpokenDate.week(phrase, saidAt: day) { return "In the week of \(monday.formatted(.dateTime.day().month())), \(isolated(phrase))" }
        return switch (date, phrase) {
        case let (date?, phrase?): "\(date.formatted(.dateTime.weekday(.wide).day().month())), \(isolated(phrase))"
        case let (date?, nil): date.formatted(.dateTime.weekday(.wide).day().month())
        case let (nil, phrase?): "\(isolated(phrase)), day not clear"
        case (nil, nil): "No date was said"
        }
    }

    /// Quotes something that may run right to left inside a line that does not.
    public static func isolated(_ quote: String) -> String { "\u{2068}“\(quote)”\u{2069}" }
}
