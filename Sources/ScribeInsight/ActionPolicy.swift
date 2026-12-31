import Foundation

/// How far Scribe may go without being asked.
public enum Freedom: String, Codable, Sendable, Comparable, CaseIterable {
    case off, suggest, askFirst, automatic

    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: Freedom, b: Freedom) -> Bool { a.rank < b.rank }

    public var title: String {
        switch self {
        case .off: "Off"
        case .suggest: "Suggest"
        case .askFirst: "Ask me first"
        case .automatic: "Do it for me"
        }
    }
}

/// Everything Scribe can do for the user beyond recording.
///
/// Sending a message and deleting something are not on the list and are not
/// switched off either. No code in Scribe does them, so there is nothing for a
/// meeting, a model or a mistake to turn on.
public enum ActionKind: String, Codable, Sendable, CaseIterable {
    case analyse, suggestName, addReminder, calendarHold, draftMessage, sendToAI

    /// The most it can ever be allowed.
    var ceiling: Freedom {
        switch self {
        case .analyse, .suggestName: .automatic
        // Other people see these, or they are somebody's to-do list.
        case .addReminder, .calendarHold, .sendToAI: .askFirst
        case .draftMessage: .suggest
        }
    }

    var standard: Freedom {
        switch self {
        case .analyse: .automatic
        case .suggestName, .draftMessage: .suggest
        case .addReminder, .calendarHold, .sendToAI: .askFirst
        }
    }

    public var title: String {
        switch self {
        case .analyse: "Read finished meetings"
        case .suggestName: "Suggest who is speaking"
        case .addReminder: "Add reminders for your promises"
        case .calendarHold: "Hold time in your calendar"
        case .draftMessage: "Draft follow-up messages"
        case .sendToAI: "Give a meeting to Claude or ChatGPT"
        }
    }

    public var choices: [Freedom] { Freedom.allCases.filter { $0 <= ceiling } }
}

public struct ActionPolicy: Codable, Sendable, Equatable {
    private var freedoms: [String: Freedom] = [:]

    public init() {}

    public func allowed(_ kind: ActionKind) -> Freedom {
        // Lowered on the way out as well as in, so that no settings file can carry
        // something past its ceiling.
        min(freedoms[kind.rawValue] ?? kind.standard, kind.ceiling)
    }

    public mutating func set(_ kind: ActionKind, _ freedom: Freedom) { freedoms[kind.rawValue] = min(freedom, kind.ceiling) }
}
