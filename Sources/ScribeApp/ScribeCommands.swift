import ScribeAudio
import ScribeCore
import SwiftUI

/// Every command, in the menu bar, where people look for commands.
@MainActor
struct ScribeCommands: Commands {
    let engine: RecordingEngine

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandMenu("Recording") {
            Button("Start Recording") { engine.start() }.keyboardShortcut("r").disabled(!engine.state.canStart)
            Button("Stop Recording") { engine.stop() }.keyboardShortcut(".").disabled(!engine.state.canStop)
            Divider()
            Button("Pause") { engine.pause() }.disabled(!engine.state.canPause)
            Button("Resume") { engine.resume() }.disabled(!engine.state.canResume)
            Button("Mark This Moment") { engine.markCurrentMoment() }.keyboardShortcut("d").disabled(!engine.state.isActive)
            Button(engine.isMicrophoneMuted ? "Unmute My Voice" : "Mute My Voice") { engine.toggleMicrophoneMute() }.keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!engine.state.isActive || !engine.settings.micEnabled)
        }
        CommandGroup(before: .sidebar) {
            ForEach(Array(MainWindowView.Pane.allCases.enumerated()), id: \.element) { index, pane in
                Button(pane.title) { engine.settings.selectedPane = pane.rawValue }.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Divider()
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find in Meetings…") { engine.settings.selectedPane = MainWindowView.Pane.ask.rawValue }.keyboardShortcut("f")
        }
    }
}
