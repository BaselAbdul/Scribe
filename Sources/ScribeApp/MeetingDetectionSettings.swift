import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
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
    /// What is to be recorded by itself, until the user has read what that means.
    @State private var confirming: Target?
    private enum Target: Identifiable { case all, app(String); var id: String { switch self { case .all: "all"; case .app(let id): id } } }
    @AppStorage("knowsRecordingByItself") private var knows = false

    private func choose(_ response: MeetingDetection.Response?, for target: Target) {
        if response == .automatic, !knows { confirming = target; return }
        switch target {
        case .all: settings.meetingDetection = response ?? .ask
        case .app(let id): if let index = settings.meetingApps.firstIndex(where: { $0.bundleIdentifier == id }) { settings.meetingApps[index].response = response }
        }
        engine.refreshMeetingDetection()
    }

    // Qualified: SwiftUI vends a `Settings` scene type of its own, and an
    // unqualified reference here is ambiguous.
    private var settings: ScribeCore.Settings { engine.settings }

    var body: some View {
        Form {
            LoginItemSection()
            Section {
                Picker("When an app opens the microphone", selection: Binding(
                    get: { settings.meetingDetection },
                    set: { choose($0, for: .all) }
                )) {
                    ForEach(MeetingDetection.Response.allCases, id: \.self) { response in
                        Text(response.label).tag(response)
                    }
                }
                .pickerStyle(.radioGroup)
            } header: {
                Text("When a call begins")
            } footer: {
                Text(explanation)
                    .font(.sized(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle("Mute me in Scribe too",
                       isOn: Binding(get: { settings.mirrorMeetingMute },
                                     set: { settings.mirrorMeetingMute = $0 }))
            } header: {
                Text("When you mute yourself")
            } footer: {
                // Says what it cannot do first. A user who reads this and turns
                // it on knowing it will not work for Meet has been told the
                // truth; one who turns it on expecting it to and finds their
                // voice in the recording has been misled by their recorder,
                // which is worse than the feature not existing.
                Text("This works with Zoom. Most other apps, and every browser, keep the microphone open while you are muted, and nobody outside can tell. Use Mute in Scribe for those.")
                    .font(.sized(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Picker("When the app leaves the call", selection: Binding(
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
                                .font(.sized(.caption))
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
                Text("When a call ends")
            } footer: {
                Text("The app has to stay away for the whole first wait, so a lost connection ends nothing. After that you have the second one to say no. If the call comes back, it all stops. A recording without one of these apps in it is never stopped, and neither is one that runs over its time in your calendar.")
                    .font(.sized(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                if settings.meetingApps.isEmpty {
                    Text("No app is on the list, so no call is noticed.")
                        .font(.sized(.caption))
                        .foregroundStyle(.secondary)
                }
                ForEach(settings.meetingApps) { app in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name)
                            Text(app.bundleIdentifier)
                                .font(.sized(.caption2))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("For \(app.name)", selection: Binding(get: { app.response }, set: { choose($0, for: .app(app.bundleIdentifier)) })) {
                            Text("As above").tag(MeetingDetection.Response?.none)
                            ForEach(MeetingDetection.Response.allCases, id: \.self) { Text($0.label).tag(MeetingDetection.Response?.some($0)) }
                        }
                        .labelsHidden().fixedSize().disabled(settings.meetingDetection == .off)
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
                            .font(.sized(.caption).weight(.medium))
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
                    .font(.sized(.caption))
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
                Text("Names")
            }
        }
        .formStyle(.grouped)
        .onAppear { liveSuggestions = MeetingMonitor.processesUsingMicrophone() }
        .alert("Record by itself?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { target in
            Button("Record by Itself") { knows = true; choose(.automatic, for: target) }
            Button("Keep Asking Me", role: .cancel) {}
        } message: { _ in
            Text("Scribe will record as soon as a call begins, with five seconds to say no. Other people are in these calls. Tell them, because in many places they have to agree before you may record them.")
        }
    }

    private var explanation: String {
        switch settings.meetingDetection {
        case .off:
            return "Scribe does not look at what other apps do."
        case .ask:
            return "When one of the apps below opens the microphone, Scribe asks once. Nothing is recorded until you say so."
        case .automatic:
            return "Scribe records by itself when one of these apps opens the microphone. First it "
                + "counts down from five, and you can say no. In a browser it waits another twenty "
                + "seconds, because a page may only be testing the microphone. While it records, "
                + "the menu bar shows it."
        }
    }

    /// Live microphone users that are not already watched, so the list does not
    /// suggest what it already contains.
    private var calendarExplanation: String {
        guard settings.calendarNaming else {
            return "A recording is named after what it was about, once Scribe has read it."
        }
        switch engine.calendarTitles.access {
        case .granted:
            return "A recording is named after the meeting in your calendar at that time. Without one, it is named after what it was about. A name that you give is never changed."
        case .denied:
            return "Scribe may not read your calendar. A recording is named after what it was about, once it has been read."
        case .restricted:
            return "This Mac does not let apps read the calendar. A recording is named after what it was about, once it has been read."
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
