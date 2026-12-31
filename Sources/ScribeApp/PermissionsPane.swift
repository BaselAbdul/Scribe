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
                    explanation: "Records your own voice from the selected input device.",
                    status: permissions.microphone,
                    pane: .microphone,
                    actionTitle: permissions.microphone == .notDetermined ? "Request Access" : nil,
                    action: { Task { await permissions.requestMicrophone() } })

                PermissionRow(
                    title: PrivacyPane.screenAndSystemAudio.title,
                    systemImage: AudioSource.systemAudio.symbol,
                    explanation: "Records everyone else in the call. This is a separate "
                               + "permission from the microphone: macOS files it under "
                               + "Privacy & Security → Screen & System Audio Recording, "
                               + "not under Microphone.",
                    status: permissions.systemAudio,
                    pane: .screenAndSystemAudio,
                    actionTitle: "Check Again",
                    action: { permissions.requestSystemAudio() })
            } header: {
                Text("Required to Record")
            } footer: {
                Text("macOS only re-reads a changed grant when the app is relaunched, "
                     + "so quit and reopen Scribe after granting one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                if permissions.allGranted {
                    Label("Everything needed to record is in place.",
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Palette.ink)
                } else {
                    Label("Recording will be incomplete until the grants above are given.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.ink)
                }
            }

            Section {
                LabeledContent("Recorder state") {
                    Text(engine.state.label)
                }
                LabeledContent("Microphone callbacks") {
                    Text("\(engine.micCallbacks)")
                        .monospacedDigit()
                }
                LabeledContent("System audio callbacks") {
                    Text("\(engine.systemTapCallbacks)")
                        .monospacedDigit()
                }
                LabeledContent("System audio tap") {
                    Text(engine.systemAudioActive ? "Active" : "Not running")
                }
                if let error = engine.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("A tap that is active but never delivers a callback means the "
                     + "system audio grant is missing, even though nothing was denied "
                     + "out loud.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem {
                Button {
                    permissions.refresh()
                } label: {
                    Label("Re-check", systemImage: "arrow.clockwise")
                }
                .help("Re-check every permission")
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
                        .font(.headline)
                    PermissionBadge(status: status)
                }

                Text(explanation)
                    .font(.caption)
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
            .font(.caption.weight(.medium))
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
