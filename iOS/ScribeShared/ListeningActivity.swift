import ActivityKit
import AppIntents
import Foundation

/// The recording, on the Lock Screen and in the Dynamic Island.
struct ListeningActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var isPaused: Bool
        /// The system counts from here by itself.
        var countsFrom: Date
        var elapsed: TimeInterval
        var endsAt: Date?
        var marks: Int
    }
}

/// What the buttons outside the app do. The app fills these in when it starts, since
/// the recorder is there and not in the widget.
@MainActor
enum ListeningCommands {
    static var start: () async throws -> Void = { throw CocoaError(.featureUnsupported) }
    static var stop: () async -> Void = {}
    static var togglePause: () async -> Void = {}
    static var mark: () async -> Void = {}
}

/// Starts recording without opening Scribe.
///
/// An `AudioRecordingIntent` is the one way iOS lets the microphone be switched on from
/// the Lock Screen, and in return it wants the recording shown there for as long as it
/// lasts, which is what a person would want too.
struct ListenOnPhoneIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Listen"
    static let description = IntentDescription("Starts recording with this iPhone, without opening Scribe.")

    @MainActor func perform() async throws -> some IntentResult {
        try await ListeningCommands.start()
        return .result()
    }
}

struct StopOnPhoneIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Listening"
    @MainActor func perform() async throws -> some IntentResult { await ListeningCommands.stop(); return .result() }
}

struct PauseOnPhoneIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Pause or Resume"
    @MainActor func perform() async throws -> some IntentResult { await ListeningCommands.togglePause(); return .result() }
}

struct MarkOnPhoneIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mark This Moment"
    @MainActor func perform() async throws -> some IntentResult { await ListeningCommands.mark(); return .result() }
}
