import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Every command, in the menu bar, where people look for commands.
@MainActor
struct ScribeCommands: Commands {
    let engine: RecordingEngine
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let _ = delegate.provideMainWindowOpener { [openWindow] in openWindow(id: WindowID.main) }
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
            Button("Larger Text") { TextScale.shared.grow() }.keyboardShortcut("+").disabled(!TextScale.shared.canGrow)
            Button("Smaller Text") { TextScale.shared.shrink() }.keyboardShortcut("-").disabled(!TextScale.shared.canShrink)
            Button("Normal Text") { TextScale.shared.reset() }.keyboardShortcut("0").disabled(TextScale.shared.factor == 1)
            Divider()
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find in Meetings…") { engine.settings.selectedPane = MainWindowView.Pane.ask.rawValue }.keyboardShortcut("f")
        }
    }
}
