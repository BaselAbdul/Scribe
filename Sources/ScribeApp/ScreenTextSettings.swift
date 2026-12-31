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
                Text("Screen text")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("""
                        Slides, shared documents, code and chat are what carry the \
                        context of an online meeting, and none of it is spoken. Scribe \
                        can read the text off your meeting window every couple of \
                        seconds and keep it beside the transcript, timestamped, so a \
                        slide shown twenty minutes in sits next to what was being said \
                        at the time.
                        """)
                    Text("""
                        Nothing leaves your Mac. The text is recognised on device, and \
                        no screenshots are kept — only the text, which is a few tens of \
                        kilobytes an hour rather than the gigabytes a screen recording \
                        would be.
                        """)
                    Text("""
                        Turning this on asks macOS for permission to record the screen. \
                        That permission is broad; what Scribe does with it is not. It \
                        captures one window or one application, chosen below, and never \
                        your whole desktop, so notifications, password managers and \
                        unrelated tabs are not captured even while it is running.
                        """)
                }
                .font(.caption)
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
                Text("macOS has granted Scribe permission to record the screen.")
            case .denied, .notDetermined:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.ink)
                VStack(alignment: .leading, spacing: 4) {
                    Text("macOS has not granted permission to record the screen yet.")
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
                    Text("Permission state unknown.")
                }
            }
            Spacer()
        }
        .font(.callout)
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

            Button("Refresh the list of windows") {
                Task { applications = await ScreenTextRecorder.capturableApplications() }
            }
            .buttonStyle(.link)
        } header: {
            Text("What is captured")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(settings.screenTextSource.explanation)
                Text("""
                    An application rather than a particular window, because window \
                    identifiers do not survive the app being relaunched — Scribe finds \
                    the right window when the recording starts.
                    """)
            }
            .font(.caption)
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
            Picker("Check the screen", selection: Binding(
                get: { settings.screenTextInterval },
                set: { settings.screenTextInterval = $0 }
            )) {
                Text("Every second").tag(1.0)
                Text("Every 2 seconds").tag(2.0)
                Text("Every 5 seconds").tag(5.0)
                Text("Every 10 seconds").tag(10.0)
            }
            Toggle("Show what is being read while recording", isOn: Binding(
                get: { settings.screenTextShowsLiveIndicator },
                set: { settings.screenTextShowsLiveIndicator = $0 }
            ))
        } footer: {
            Text("""
                Text is only recognised when the screen actually changes, so a slide \
                left up for ten minutes costs nothing after the first read no matter \
                which interval is chosen. macOS shows its own indicator whenever \
                anything is recording the screen; this adds what Scribe is reading, \
                which is the part the system indicator cannot tell you.
                """)
            .font(.caption)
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
            Text("""
                Spoken Urdu and spoken Hindi are transcribed as usual. This is only \
                about writing on the screen.
                """)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: What it cost

    @ViewBuilder
    private var costSection: some View {
        Section {
            Text(engine.screenTextCost.summary)
                .font(.callout)
                .textSelection(.enabled)
        } header: {
            Text("What it has cost")
        } footer: {
            Text("""
                Measured rather than estimated. This feature is only worth having if \
                it is cheap, so the numbers are here to be checked against your own \
                meetings.
                """)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
