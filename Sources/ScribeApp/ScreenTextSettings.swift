import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Whether Scribe reads the text on screen while recording, and from what.
///
/// This pane carries more prose than the others, on purpose. Switching this on
/// asks for the Screen Recording grant, which is the permission that in general
/// allows an app to read anything visible — including things this feature has no
/// interest in. A user cannot weigh that against one line of UI copy, so the
/// explanation is here, next to the switch, at the moment they are deciding,
/// rather than in a release note they will not read.
///
/// It also says plainly what cannot be read. Urdu written in Nastaliq is not
/// recognised by macOS at all, and this user reads Urdu; leaving that to be
/// discovered would mean someone believing their shared material was captured
/// when it was not.
@MainActor
struct ScreenTextSettings: View {

    @Environment(RecordingEngine.self) private var engine
    @State private var applications: [(bundleIdentifier: String, name: String,
                                      windowTitle: String?)] = []
    @State private var screenPermission: PermissionStatus = .unknown
    @State private var isCheckingPermission = false

    // Qualified: SwiftUI vends a `Settings` scene type of its own.
    private var settings: ScribeCore.Settings { engine.settings }

    var body: some View {
        Form {
            Section {
                Toggle("Read the text on screen while recording", isOn: Binding(
                    get: { settings.screenTextEnabled },
                    set: { settings.screenTextEnabled = $0
                           if $0 { checkPermission() } }
                ))
                if settings.screenTextEnabled {
                    permissionRow
                }
            } header: {
                Text("Words on the screen")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("What is on a slide is often never said. Scribe reads it off your meeting window and puts it next to what was being said then.")
                    Text("It is read on this Mac. Only the words are kept, and no picture.")
                    Text("Your Mac will ask whether Scribe may record the screen. Scribe looks at one window or app, which you choose, and never at the whole screen.")
                }
                .font(.sized(.caption))
                .foregroundStyle(.secondary)
            }

            if settings.screenTextEnabled {
                sourceSection
                detailSection
                limitationsSection
                if engine.isReadingScreen || engine.screenTextCost.captureSeconds > 0 {
                    costSection
                }
            }
        }
        .formStyle(.grouped)
        .task {
            if settings.screenTextEnabled { checkPermission() }
            applications = await ScreenTextRecorder.capturableApplications()
        }
    }

    // MARK: Permission

    @ViewBuilder
    private var permissionRow: some View {
        HStack(spacing: 8) {
            switch screenPermission {
            case .granted:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.ink)
                Text("Your Mac lets Scribe see the screen.")
            case .denied, .notDetermined:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.ink)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your Mac does not let Scribe see the screen yet.")
                    // The first capture is what prompts, and the prompt only
                    // appears once. After that the only route is the Settings
                    // pane, so the button goes straight there rather than
                    // pretending a retry will re-ask.
                    Button("Open Privacy & Security…") {
                        Permissions.openSettings(.screenAndSystemAudio)
                    }
                    .buttonStyle(.link)
                }
            case .unknown:
                if isCheckingPermission {
                    ProgressView().controlSize(.small)
                    Text("Checking…")
                } else {
                    Text("Not known yet.")
                }
            }
            Spacer()
        }
        .font(.sized(.callout))
    }

    private func checkPermission() {
        isCheckingPermission = true
        Task {
            let status = await ScreenTextRecorder.screenRecordingStatus()
            screenPermission = status
            isCheckingPermission = false
        }
    }

    // MARK: What to capture

    @ViewBuilder
    private var sourceSection: some View {
        Section {
            Picker("Read text from", selection: Binding(
                get: { sourceSelection },
                set: { apply(selection: $0) }
            )) {
                Text("Whichever meeting app is on screen").tag("meeting")
                if applications.isEmpty {
                    Text("No other windows are open").tag("none").disabled(true)
                } else {
                    ForEach(applications, id: \.bundleIdentifier) { application in
                        Text(application.name).tag(application.bundleIdentifier)
                    }
                }
            }
            .pickerStyle(.menu)

            Button("Look Again") {
                Task { applications = await ScreenTextRecorder.capturableApplications() }
            }
            .buttonStyle(.link)
        } header: {
            Text("What is read")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(settings.screenTextSource.explanation)
                Text("Scribe finds the right window of it when a recording starts.")
            }
            .font(.sized(.caption))
            .foregroundStyle(.secondary)
        }
    }

    private var sourceSelection: String {
        switch settings.screenTextSource {
        case .meetingApp: "meeting"
        case .application(let bundleIdentifier, _): bundleIdentifier
        }
    }

    private func apply(selection: String) {
        guard selection != "meeting" else {
            settings.screenTextSource = .meetingApp
            return
        }
        guard let application = applications.first(where: {
            $0.bundleIdentifier == selection
        }) else { return }
        settings.screenTextSource = .application(bundleIdentifier: application.bundleIdentifier,
                                                name: application.name)
    }

    // MARK: How often, and how visible

    @ViewBuilder
    private var detailSection: some View {
        Section {
            Picker("Look at the screen", selection: Binding(
                get: { settings.screenTextInterval },
                set: { settings.screenTextInterval = $0 }
            )) {
                Text("Every second").tag(1.0)
                Text("Every 2 seconds").tag(2.0)
                Text("Every 5 seconds").tag(5.0)
                Text("Every 10 seconds").tag(10.0)
            }
            Toggle("Show what is being read", isOn: Binding(
                get: { settings.screenTextShowsLiveIndicator },
                set: { settings.screenTextShowsLiveIndicator = $0 }
            ))
        } footer: {
            Text("A slide that stays is read once, however often Scribe looks.")
            .font(.sized(.caption))
            .foregroundStyle(.secondary)
        }
    }

    // MARK: What cannot be read

    @ViewBuilder
    private var limitationsSection: some View {
        Section {
            Label {
                Text(ScreenText.urduLimitation)
            } icon: {
                Image(systemName: "character.textbox").foregroundStyle(Palette.ink)
            }
            if let explanation = engine.screenTextAvailability.explanation {
                Label {
                    Text(explanation)
                } icon: {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                }
            }
            Label {
                Text(ScreenText.mixedScriptCaveat)
            } icon: {
                Image(systemName: "text.badge.xmark").foregroundStyle(.secondary)
            }
        } header: {
            Text("What cannot be read")
        } footer: {
            Text("This is only about writing on the screen. What is spoken is written down in every language.")
            .font(.sized(.caption))
            .foregroundStyle(.secondary)
        }
    }

    // MARK: What it cost

    @ViewBuilder
    private var costSection: some View {
        Section {
            Text(engine.screenTextCost.summary)
                .font(.sized(.callout))
                .textSelection(.enabled)
        } header: {
            Text("What it takes")
        } footer: {
            Text("What reading the screen has taken from your Mac.")
            .font(.sized(.caption))
            .foregroundStyle(.secondary)
        }
    }
}
