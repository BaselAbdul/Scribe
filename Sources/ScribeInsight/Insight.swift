import Foundation
import ScribeCore

/// What kind of thing was found in a meeting.
public enum InsightKind: String, Codable, Sendable, CaseIterable {
    case decision, commitment, openQuestion, risk, disagreement, keyFact, idea
}

/// The words something rests on, and where to hear them.
public struct Evidence: Codable, Sendable, Equatable {
    public enum Origin: String, Codable, Sendable { case speech, screen }

    public var lineIDs: [UUID]
    /// As it was said, not as the model typed it back.
    public var quote: String
    /// The same in English, when it was said in another language. For reading only: what
    /// is checked is always the quote.
    public var english: String?
    public var start: TimeInterval
    public var end: TimeInterval
    public var origin: Origin

    public init(lineIDs: [UUID], quote: String, start: TimeInterval, end: TimeInterval, origin: Origin, english: String? = nil) {
        self.lineIDs = lineIDs
        self.quote = quote
        self.english = english
        self.start = start
        self.end = end
        self.origin = origin
    }

    func overlaps(_ other: Evidence) -> Bool {
        !Set(lineIDs).isDisjoint(with: other.lineIDs) || start < other.end && other.start < end
    }
}

/// Why something was removed. The three mean different things: one is a mistake to
/// learn from, one is taste, and one is housekeeping.
public enum DismissReason: String, Codable, Sendable, CaseIterable {
    case wrong, notImportant, duplicate
}

public enum InsightState: Codable, Sendable, Equatable {
    case open
    case done
    case dismissed(DismissReason)
}

/// Who found it.
public enum InsightAuthor: String, Codable, Sendable {
    case local, claude, chatGPT, user
}

/// Something that was said one way and later another.
public struct InsightChange: Codable, Sendable, Equatable {
    public var from: String
    public var to: String
    public var at: TimeInterval

    public init(from: String, to: String, at: TimeInterval) {
        self.from = from
        self.to = to
        self.at = at
    }
}

public struct Insight: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var kind: InsightKind
    /// In plain English, whatever language it was said in.
    public var text: String
    /// A `SessionPerson`, or `nil` when nobody took it on.
    public var ownerID: String?
    /// What was said about when, kept because it is often all there is.
    public var duePhrase: String?
    public var dueDate: Date?
    public var evidence: [Evidence]
    public var history: [InsightChange]
    public var state: InsightState
    public var author: InsightAuthor
    public var certainty: Certainty
    /// What the second opinion was. `nil` when there was none, and then it is shown.
    public var verdict: Verdict?

    public init(id: UUID = UUID(), kind: InsightKind, text: String, ownerID: String? = nil, duePhrase: String? = nil,
                dueDate: Date? = nil, evidence: [Evidence], history: [InsightChange] = [], state: InsightState = .open,
                author: InsightAuthor = .local, certainty: Certainty = .likely) {
        self.id = id
        self.kind = kind
        self.text = text
        self.ownerID = ownerID
        self.duePhrase = duePhrase
        self.dueDate = dueDate
        self.evidence = evidence
        self.history = history
        self.state = state
        self.author = author
        self.certainty = certainty
    }

    /// Worth showing straight away.
    public var isProminent: Bool { (verdict ?? .real) == .real }
    public var isDismissed: Bool { if case .dismissed = state { true } else { false } }
    /// Where in the meeting it first came up.
    public var firstHeard: TimeInterval { evidence.map(\.start).min() ?? 0 }
}

/// One sentence of the brief, and what it rests on.
public struct BriefLine: Codable, Sendable, Equatable {
    public var text: String
    public var insightIDs: [UUID]

    public init(text: String, insightIDs: [UUID]) {
        self.text = text
        self.insightIDs = insightIDs
    }
}

/// What became of one stretch of a meeting.
public struct CoverageSpan: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable, CaseIterable {
        case used, smallTalk, unclear, noSpeech, notAnalysed
    }

    public var start: TimeInterval
    public var end: TimeInterval
    public var status: Status

    public init(start: TimeInterval, end: TimeInterval, status: Status) {
        self.start = start
        self.end = end
        self.status = status
    }
}

/// Everything understood about one meeting.
public struct MeetingInsights: Codable, Sendable, Equatable {
    public static let formatVersion = 1

    public var formatVersion: Int
    public var sessionID: UUID
    /// Which transcript this was made from. A different one means it is out of date.
    public var transcriptFingerprint: String
    public var modelID: String
    public var createdAt: Date
    public var brief: [BriefLine]
    public var insights: [Insight]
    /// Subjects that had content and led to nothing listed above.
    public var alsoDiscussed: [String]
    public var coverage: [CoverageSpan]
    /// How many things the model pointed at whose words could not be found. `nil` when it
    /// was read before this was counted.
    public var refused: Int?
    /// What it was about, part by part. `nil` when it was read before there was one.
    public var outline: Outline?
    /// What was said about the user's own notes.
    public var notes: [FilledNote]?
    /// What the meeting could be called. Used only while nobody has named it.
    public var title: String?

    public init(sessionID: UUID, transcriptFingerprint: String, modelID: String,
                createdAt: Date = Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded()),
                brief: [BriefLine], insights: [Insight], alsoDiscussed: [String] = [], coverage: [CoverageSpan]) {
        formatVersion = Self.formatVersion
        self.sessionID = sessionID
        self.transcriptFingerprint = transcriptFingerprint
        self.modelID = modelID
        self.createdAt = createdAt
        self.brief = brief
        self.insights = insights
        self.alsoDiscussed = alsoDiscussed
        self.coverage = coverage
    }

    /// Carries the user's own decisions into a newer reading of the same meeting.
    ///
    /// Understanding a meeting again may word everything differently. Ticking
    /// something off, or saying it is wrong, was about the thing and not the wording.
    public func keepingChoices(from old: MeetingInsights) -> MeetingInsights {
        var fresh = self
        let same = InsightMerger.pairs(old.insights, with: insights)
        for (index, previous) in old.insights.enumerated() where previous.state != .open || previous.author != .local {
            if let place = same[index] {
                fresh.insights[place].id = previous.id
                fresh.insights[place].state = previous.state
            } else if previous.author != .local || previous.state == .done {
                fresh.insights.append(previous)
            }
        }
        return fresh
    }

    /// Decisions made on another device, each about one finding. Everything else is left as
    /// it is.
    public func applying(_ states: [UUID: InsightState]) -> MeetingInsights {
        var after = self
        for index in after.insights.indices { if let state = states[after.insights[index].id] { after.insights[index].state = state } }
        return after
    }

    /// Puts in what was decided while this was being worked out.
    ///
    /// - Parameters:
    ///   - now: how things stand.
    ///   - before: how they stood when the work began.
    public func addingDecisions(from now: MeetingInsights, since before: MeetingInsights) -> MeetingInsights {
        var fresh = self
        for one in now.insights {
            if let then = before.insights.first(where: { $0.id == one.id }) {
                guard then.state != one.state, let index = fresh.insights.firstIndex(where: { $0.id == one.id }) else { continue }
                fresh.insights[index].state = one.state
            } else if !fresh.insights.contains(where: { $0.id == one.id }) { fresh.insights.append(one) }
        }
        return fresh
    }

    /// What is said instead of "nothing was decided" when that is not known.
    public static func unproven(_ count: Int) -> String {
        (count == 1 ? "Scribe noticed one thing but could not find the exact words for it." : "Scribe noticed \(count) things but could not find the exact words for them.")
            + " The transcript may be unclear."
    }

    public var minutesUnderstood: (understood: Int, total: Int) {
        let total = coverage.reduce(0) { $0 + $1.end - $1.start }
        let lost = coverage.filter { $0.status == .unclear || $0.status == .notAnalysed }.reduce(0) { $0 + $1.end - $1.start }
        // Rounded so that a gap of a few seconds never reads as "all of it".
        let whole = Int((total / 60).rounded(.up))
        return (lost < 1 ? whole : min(whole - 1, Int(((total - lost) / 60).rounded())), whole)
    }
}
