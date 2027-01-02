import Foundation

/// The seconds between an app taking the microphone and Scribe recording by itself.
///
/// Nothing is recorded in them. Starting at once and throwing it away on a "no" would lose
/// nothing of a meeting, but then Scribe would have to delete recordings by itself, and it
/// never does that.
public struct AutoStart: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        /// Too early to tell. Nobody is asked.
        case wait
        case countdown(Int)
        case record
        case giveUp
    }

    public static let countdown: TimeInterval = 5
    /// A page that tests the microphone is done with it by then.
    public static let browserWait: TimeInterval = 20

    public let app: MeetingApp
    private let began: Date
    private var lastHeard: Date

    public init(app: MeetingApp, at date: Date) {
        self.app = app
        began = date
        lastHeard = date
    }

    private var isBrowser: Bool { Self.browsers.contains { app.bundleIdentifier == $0 || app.bundleIdentifier.hasPrefix($0 + ".") } }
    private static let browsers = ["com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox", "company.thebrowser", "com.microsoft.edgemac", "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi"]

    public mutating func step(now: Date, isUsingMicrophone: Bool) -> Step {
        if isUsingMicrophone { lastHeard = now }
        // A mute lets go of the microphone for a moment.
        if now.timeIntervalSince(lastHeard) >= 3 { return .giveUp }
        let passed = now.timeIntervalSince(began) - (isBrowser ? Self.browserWait : 0)
        if passed < 0 { return .wait }
        return passed >= Self.countdown ? .record : .countdown(Int((Self.countdown - passed).rounded(.up)))
    }
}
