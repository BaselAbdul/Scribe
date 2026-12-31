import Foundation

/// Decides when Scribe may speak up, and when it should stop trying.
public struct BriefTiming: Codable, Sendable, Equatable {
    public enum Moment: String, Codable, Sendable, CaseIterable { case meetingRead, morning, beforeMeeting }
    public enum Decision: Sendable, Equatable { case now, later, never }

    static let mostPerDay = 4
    static let mostIgnored = 3

    private var sent: [Date] = []
    private var lastMorning: Date?
    /// Shown and not opened, in a row, for each kind.
    private var ignored: [String: Int] = [:]

    public init() {}

    public mutating func decide(_ moment: Moment, at now: Date, isRecording: Bool, calendar: Calendar = .current) -> Decision {
        if ignored[moment.rawValue, default: 0] >= Self.mostIgnored { return .never }
        if isRecording { return .later }
        sent.removeAll { !calendar.isDate($0, inSameDayAs: now) }
        guard sent.count < Self.mostPerDay else { return .never }
        if moment == .morning {
            if let lastMorning, calendar.isDate(lastMorning, inSameDayAs: now) { return .never }
            lastMorning = now
        }
        sent.append(now)
        ignored[moment.rawValue, default: 0] += 1
        return .now
    }

    /// The user looked at one, so they are wanted.
    public mutating func opened(_ moment: Moment) { ignored[moment.rawValue] = 0 }
    public mutating func wake(_ moment: Moment) { ignored[moment.rawValue] = 0 }

    /// The kinds that turned themselves off, which Today mentions.
    public var quieted: [Moment] { Moment.allCases.filter { ignored[$0.rawValue, default: 0] >= Self.mostIgnored } }

    /// A count and never the content, because the screen may be shared.
    public static func words(_ moment: Moment, count: Int) -> String {
        switch moment {
        case .meetingRead: "Your meeting is ready. \(count) \(count == 1 ? "thing" : "things") to look at."
        case .morning: "\(count) \(count == 1 ? "thing is" : "things are") due today."
        case .beforeMeeting: "Before your next meeting: \(count) open \(count == 1 ? "promise" : "promises")."
        }
    }
}
