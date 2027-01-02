import AppIntents
import Foundation

// This file is also compiled by itself, by Scripts/bundle.sh, to write the description that
// Shortcuts and Siri read. Xcode does that for its own projects, and Scribe has none on the
// Mac. So nothing here may use anything from another file.

/// What the actions below need from the app. Filled in when it starts.
@MainActor
enum IntentDesk {
    static var start: () async -> String = { "Scribe is still opening. Try again in a moment." }
    static var stop: () async -> String = { "Scribe is not recording." }
    static var ask: (String) async -> String = { _ in "Scribe is still opening. Try again in a moment." }
    static var lastSummary: () async -> String = { "No meeting has been read yet." }
}

struct StartRecordingAction: AppIntent {
    static let title: LocalizedStringResource = "Start Recording"
    static let description = IntentDescription("Records this meeting in Scribe: you, and everyone on the call.")
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: "\(await IntentDesk.start())") }
}

struct StopRecordingAction: AppIntent {
    static let title: LocalizedStringResource = "Stop Recording"
    static let description = IntentDescription("Ends the recording in Scribe. Everything is kept.")
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: "\(await IntentDesk.stop())") }
}

struct AskMeetingsAction: AppIntent {
    static let title: LocalizedStringResource = "Ask My Meetings"
    static let description = IntentDescription("Answers a question from what was said in your meetings. It is done on this Mac.")
    static let openAppWhenRun = false

    @Parameter(title: "Question", requestValueDialog: "What do you want to know?")
    var question: String

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let answer = await IntentDesk.ask(question)
        return .result(value: answer, dialog: "\(answer)")
    }
}

struct LastSummaryAction: AppIntent {
    static let title: LocalizedStringResource = "Get the Last Summary"
    static let description = IntentDescription("The short summary of your last meeting, as text.")
    static let openAppWhenRun = false

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = await IntentDesk.lastSummary()
        return .result(value: text, dialog: "\(text)")
    }
}

struct ScribeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartRecordingAction(), phrases: ["Record this meeting with \(.applicationName)", "Start recording in \(.applicationName)"], shortTitle: "Record", systemImageName: "record.circle")
        AppShortcut(intent: StopRecordingAction(), phrases: ["Stop recording in \(.applicationName)"], shortTitle: "Stop", systemImageName: "stop.circle")
        AppShortcut(intent: AskMeetingsAction(), phrases: ["Ask \(.applicationName)"], shortTitle: "Ask", systemImageName: "questionmark.bubble")
        AppShortcut(intent: LastSummaryAction(), phrases: ["Last summary from \(.applicationName)"], shortTitle: "Last Summary", systemImageName: "text.alignleft")
    }
}
