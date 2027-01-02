import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Asked once, when somebody has meetings noticed for them and Scribe would not be there
/// after a restart.
@MainActor
struct LoginItemBanner: View {
    @Environment(RecordingEngine.self) private var engine
    private var item: LoginItem { .shared }

    var body: some View {
        if item.shouldAsk, engine.settings.meetingDetection != .off, !engine.sessions.isEmpty, engine.meetingOffer == nil, !engine.state.isActive {
            Banner(symbol: "power", text: "Open Scribe when your Mac starts?", detail: "It can only notice meetings while it is open. It stays in the menu bar and shows no window.") {
                Button("No, Thanks") { item.answered(false) }
                Button("Open at Login") { item.answered(true) }.buttonStyle(.ink)
            }
        } else if let problem = item.problem {
            Banner(symbol: "exclamationmark.triangle.fill", text: problem) { Button("Open System Settings") { item.openSystemSettings() } }
        }
    }
}

@MainActor
struct LoginItemSection: View {
    private var item: LoginItem { .shared }

    var body: some View {
        Section {
            Toggle("Open Scribe when your Mac starts", isOn: Binding(get: { item.isOn }, set: { item.set($0) }))
            if item.needsApproval { LabeledContent("Your Mac is waiting for you to allow it") { Button("Open System Settings") { item.openSystemSettings() } } }
            if let problem = item.problem { Text(problem).quiet() }
        } footer: {
            Text("It opens in the menu bar, without a window. While it is closed, no meeting is noticed.").quiet()
        }
        .onAppear { item.look() }
    }
}
