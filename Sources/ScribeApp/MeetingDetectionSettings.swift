import AppKit
import ScribeAudio
import ScribeCore
import SwiftUI

/// Which apps count as a meeting, and what Scribe does about it.
///
/// The list is editable rather than hardcoded because it is guaranteed to be
/// wrong for somebody: the shipped set is the conferencing apps that are common
/// now, and the user's actual working day may be a browser tab, an internal
/// tool, or something that did not exist when this was written.
///
/// Adding an app by bundle identifier would be a hostile thing to ask for, so
/// the add control is a file picker over `/Applications` that reads the
/// identifier out of the bundle, with the apps currently holding the microphone
/// offered as one-click suggestions.
@MainActor
struct MeetingDetectionSettings: View {

    @Environment(RecordingEngine.self) private var engine
    @State private var liveSuggestions: [String] = []

    // Qualified: SwiftUI vends a `Settings` scene type of its own, and an
    // unqualified reference here is ambiguous.
    private var settings: ScribeCore.Settings { engine.settings }

    var body: some View {
        Form {
            Section {
                Picker("When a meeting app opens the microphone", selection: Binding(
                    get: { settings.meetingDetection },
                    set: { settings.meetingDetection = $0
                           engine.refreshMeetingDetection() }
                )) {
                    ForEach(MeetingDetection.Response.allCases, id: \.self) { response in
                        Text(response.label).tag(response)
                    }
                }
                .pickerStyle(.radioGroup)
            } header: {
                Text("Detecting meetings")
            } footer: {
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle("Mute Scribe when the meeting app mutes",
                       isOn: Binding(get: { settings.mirrorMeetingMute },
                                     set: { settings.mirrorMeetingMute = $0 }))
            } header: {
                Text("Following the meeting's mute")
            } footer: {
                // Says what it cannot do first. A user who reads this and turns
                // it on knowing it will not work for Meet has been told the
                // truth; one who turns it on expecting it to and finds their
                // voice in the recording has been misled by their recorder,
                // which is worse than the feature not existing.
                Text("""
                    Only works for apps that close the microphone when you mute, and \
                    that is a minority of them. Measured on this Mac: a browser mutes by \
                    keeping the microphone open and discarding the audio inside itself, \
                    which nothing outside the browser can see — so this will not follow \
                    Google Meet, and almost certainly not Teams either. Zoom's own app \
                    does close the microphone, and this follows it.

                    Wherever it cannot follow, the Mute Microphone button in the \
                    recording bar always works. Muting in Scribe is never undone by a \
                    meeting app, and system audio keeps recording throughout either way.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Picker("When the meeting app leaves the call", selection: Binding(
                    get: { settings.meetingAutoStop },
                    set: { settings.meetingAutoStop = $0 }
                )) {
                    // The detail line matters more than usual here: three of
                    // the four options warn and two of them stop, and which is
                    // which cannot be read off a four-word label.
                    ForEach(MeetingEnd.Response.allCases, id: \.self) { response in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(response.label)
                            Text(response.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(response)
                    }
                }
                .pickerStyle(.radioGroup)

                if settings.meetingAutoStop != .off {
                    Picker("Wait first", selection: Binding(
                        get: { settings.meetingAutoStopGrace },
                        set: { settings.meetingAutoStopGrace = $0 }
                    )) {
                        Text("1 minute").tag(TimeInterval(60))
                        Text("2 minutes").tag(TimeInterval(120))
                        Text("5 minutes").tag(TimeInterval(300))
                        Text("10 minutes").tag(TimeInterval(600))
                    }
                }

                if settings.meetingAutoStop == .ask {
                    Picker("Then count down for", selection: Binding(
                        get: { settings.meetingAutoStopCountdown },
                        set: { settings.meetingAutoStopCountdown = $0 }
                    )) {
                        Text("30 seconds").tag(TimeInterval(30))
                        Text("1 minute").tag(TimeInterval(60))
                        Text("2 minutes").tag(TimeInterval(120))
                        Text("5 minutes").tag(TimeInterval(300))
                    }
                }
            } header: {
                Text("Stopping when the meeting ends")
            } footer: {
                Text("""
                    Scribe watches whether the conferencing app is still using the \
                    microphone, and treats it leaving as the end of the call — but only \
                    after it has stayed gone for the whole waiting period, so a dropped \
                    connection or a headset being swapped does not end the recording.

                    The two periods answer different questions. The first is how sure \
                    Scribe has to be that the call is over; the second is how long you \
                    get to say otherwise. If the call comes back during either, the \
                    countdown is cancelled and nothing is stopped.

                    This applies to any recording where one of the apps below was \
                    genuinely using the microphone, whether Scribe started it or you \
                    did. A recording with no meeting app in it is never stopped \
                    automatically, because there is nothing to conclude anything from.

                    A calendar event's end time never stops a recording. Meetings run \
                    over, and the part people stayed late for is usually the part worth \
                    keeping. While the scheduled slot is still running Scribe waits twice \
                    as long before concluding anything.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                if settings.meetingApps.isEmpty {
                    Text("No apps are being watched, so nothing will be detected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(settings.meetingApps) { app in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name)
                            Text(app.bundleIdentifier)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            settings.removeMeetingApp(app.bundleIdentifier)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Stop watching \(app.name)")
                    }
                }

                HStack {
                    Button("Add App…") { addApp() }
                    Button("Restore Defaults") { settings.restoreDefaultMeetingApps() }
                    Spacer()
                }

                if !newSuggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Using the microphone right now")
                            .font(.caption.weight(.medium))
                        ForEach(newSuggestions, id: \.self) { identifier in
                            Button {
                                settings.addMeetingApp(bundleIdentifier: identifier,
                                                       name: Self.displayName(for: identifier))
                            } label: {
                                Label("Add \(Self.displayName(for: identifier))",
                                      systemImage: "plus.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            } header: {
                Text("Apps that count as a meeting")
            }

            Section {
                Toggle("Name recordings after the meeting on my calendar", isOn: Binding(
                    get: { settings.calendarNaming },
                    set: { newValue in
                        settings.calendarNaming = newValue
                        // The permission is requested here, when the user asks
                        // for the feature, rather than at the record button —
                        // where a dialog would stand between them and the
                        // meeting they are trying to capture.
                        if newValue { Task { await engine.requestCalendarAccess() } }
                    }))

                Text(calendarExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if settings.calendarNaming, engine.calendarTitles.access == .denied {
                    Button("Open Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            } header: {
                Text("Naming")
            }
        }
        .formStyle(.grouped)
        .onAppear { liveSuggestions = MeetingMonitor.processesUsingMicrophone() }
    }

    private var explanation: String {
        switch settings.meetingDetection {
        case .off:
            return "Scribe is not watching what other apps do with the microphone."
        case .ask:
            return "Scribe watches for one of these apps opening the microphone and offers to "
                + "record. It asks once per call, so declining will not bring it back during "
                + "the same meeting. Nothing is recorded until you say so."
        case .automatic:
            return "Scribe starts recording as soon as one of these apps opens the microphone. "
                + "Bear in mind that these apps also open the microphone for things that are "
                + "not meetings — a headset test, or a browser tab asking for permission — so "
                + "this will sometimes record something you did not mean to keep."
        }
    }

    /// Live microphone users that are not already watched, so the list does not
    /// suggest what it already contains.
    private var calendarExplanation: String {
        guard settings.calendarNaming else {
            return "Recordings are named after the date and time they were made."
        }
        switch engine.calendarTitles.access {
        case .granted:
            return "A new recording takes the name of the meeting it starts inside, or within "
                + "ten minutes of. All-day events, meetings you declined, and blocks with no "
                + "other attendees are skipped. Renaming a recording yourself is permanent — "
                + "Scribe will not name over it."
        case .denied:
            return "Scribe does not have permission to read your calendar, so recordings keep "
                + "their date-and-time names."
        case .restricted:
            return "Calendar access is restricted on this Mac, so recordings keep their "
                + "date-and-time names."
        case .notDetermined:
            return "Scribe will ask for permission to read your calendar."
        }
    }

    /// Matched the same way the detection matches, so a suggestion never offers
    /// to add `com.google.Chrome.helper` to a list that already has Chrome on
    /// it — the helper is the process that holds the microphone, but the app is
    /// what the list is about.
    private var newSuggestions: [String] {
        liveSuggestions.filter { identifier in
            MeetingDetection.match(identifier, in: settings.meetingApps) == nil
            && MeetingDetection.match(identifier,
                                      in: [MeetingApp(bundleIdentifier: Bundle.main.bundleIdentifier ?? "",
                                                      name: "Scribe")]) == nil
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Watch"
        panel.message = "Choose an app whose microphone use should count as a meeting."
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier
        else { return }
        let name = FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "")
        settings.addMeetingApp(bundleIdentifier: identifier, name: name)
    }

    private static func displayName(for bundleIdentifier: String) -> String {
        guard let url = NSWorkspace.shared
            .urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return bundleIdentifier
        }
        return FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "")
    }
}
