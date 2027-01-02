import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

@MainActor
struct PermissionsPane: View {

    @Environment(RecordingEngine.self) private var engine

    private var permissions: Permissions { engine.permissions }

    var body: some View {
        Form {
            Section {
                PermissionRow(
                    title: PrivacyPane.microphone.title,
                    systemImage: AudioSource.microphone.symbol,
                    explanation: "To hear you.",
                    status: permissions.microphone,
                    pane: .microphone,
                    actionTitle: permissions.microphone == .notDetermined ? "Request Access" : nil,
                    action: { Task { await permissions.requestMicrophone() } })

                PermissionRow(
                    title: PrivacyPane.screenAndSystemAudio.title,
                    systemImage: AudioSource.systemAudio.symbol,
                    explanation: "To hear the others in a call. It has its own place in System Settings, apart from the microphone.",
                    status: permissions.systemAudio,
                    pane: .screenAndSystemAudio,
                    actionTitle: "Check Again",
                    action: { permissions.requestSystemAudio() })
            } header: {
                Text("What Scribe needs")
            } footer: {
                Text("After you change one, quit Scribe and open it again.")
                    .font(.sized(.caption))
                    .foregroundStyle(.secondary)
            }

            Section {
                if permissions.allGranted {
                    Label("Scribe has everything it needs.",
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Palette.ink)
                } else {
                    Label("Something is missing, and a recording would not be complete.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.ink)
                }
            }

            Section {
                // Nobody needs these to use Scribe. Somebody who reports a fault may be asked for them.
                DisclosureGroup("For a fault report") {
                    LabeledContent("State", value: engine.state.label)
                    LabeledContent("Pieces of sound from the microphone", value: engine.micCallbacks.formatted())
                    LabeledContent("Pieces of sound from the call", value: engine.systemTapCallbacks.formatted())
                    LabeledContent("Listening to the call", value: engine.systemAudioActive ? "Yes" : "No")
                    if let error = engine.lastError { Text(error).font(.sized(.caption)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem {
                Button {
                    permissions.refresh()
                } label: {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
                .help("Check every permission again")
            }
        }
        .onAppear { permissions.refresh() }
    }
}

@MainActor
struct PermissionRow: View {

    let title: String
    let systemImage: String
    let explanation: String
    let status: PermissionStatus
    let pane: PrivacyPane
    /// `nil` when there is nothing useful to request — a denial can only be
    /// undone in System Settings.
    let actionTitle: String?
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.sized(.headline))
                    PermissionBadge(status: status)
                }

                Text(explanation)
                    .font(.sized(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    if let actionTitle {
                        Button(actionTitle, action: action)
                    }
                    Button("Open System Settings") {
                        Permissions.openSettings(pane)
                    }
                }
                .controlSize(.small)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

@MainActor
struct PermissionBadge: View {

    let status: PermissionStatus

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.sized(.caption).weight(.medium))
            .foregroundStyle(tint)
    }

    private var text: String {
        switch status {
        case .granted: "Granted"
        case .denied: "Denied"
        case .notDetermined: "Not requested"
        case .unknown: "Unknown"
        }
    }

    private var symbol: String {
        switch status {
        case .granted: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .notDetermined: "questionmark.circle"
        case .unknown: "questionmark.circle"
        }
    }

    private var tint: Color {
        switch status {
        case .granted: Palette.ink
        case .denied: Palette.ink
        case .notDetermined, .unknown: Palette.ink
        }
    }
}
