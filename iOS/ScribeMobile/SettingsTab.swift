import AppIntents
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Settings, bound straight to `ScribeCore`'s `Settings`.
///
/// Three of the Mac's controls are absent rather than disabled:
/// `systemAudioEnabled` and `systemAudioGain`, because no iOS app can record
/// another app's audio and a dimmed switch would imply a grant that does not
/// exist; and `preferredMicDeviceUID`, because route selection on iOS belongs
/// to the user through Control Centre and an app that overrode it would be
/// fighting the OS.
struct SettingsTab: View {

    @Environment(RecordingEngine.self) private var engine
    @Environment(Settings.self) private var settings
    @State private var isShowingVocabulary = false

    var body: some View {
        @Bindable var settings = settings

        return NavigationStack {
            ScrollViewReader { proxy in
            Form {
                Group {
                MacSection()
                Section {
                    NavigationLink { StandbyScreen() } label: { LabeledContent("Start this iPhone from your Watch") { Text(engine.isArmed ? "On" : "Off") } }
                } header: { Text("Apple Watch") } footer: {
                    Text("Your Watch listens with its own microphone and needs none of this. Turn it on only when this iPhone is better placed to hear.")
                }
                Section("Siri") { SiriTipView(intent: StartRecordingIntent()); ShortcutsLink() }
                Section("Microphone") {
                    LabeledContent("Permission") {
                        PermissionBadge(status: engine.permissions.microphone)
                    }
                    if engine.permissions.microphone == .denied {
                        Button("Open Settings") {
                            Permissions.openSettings(.microphone)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("My volume").font(.subheadline)
                        Slider(value: $settings.micGain, in: 0...2)
                    }
                }

                Section {
                    Toggle("Write while recording",
                           isOn: $settings.liveTranscriptionEnabled)
                    Picker("Write Urdu and Hindi in", selection: $settings.scriptPreference) {
                        ForEach(ScriptPreference.allCases, id: \.self) { preference in
                            Text(preference.displayName).tag(preference)
                        }
                    }
                } header: {
                    Text("Writing it down")
                } footer: {
                    // Says why the default is off, rather than leaving the user
                    // to assume the feature is broken.
                    Text("An iPhone can only do this while Scribe is open and the screen is on. Your Mac does it by itself afterwards, and better.")
                }

                Section {
                    Picker("Stop by itself after", selection: Binding(
                        get: { settings.autoStopAfter ?? 0 },
                        set: { engine.setAutoStop($0 == 0 ? nil : $0) })) {
                            Text("Never").tag(TimeInterval(0))
                            Text("15 minutes").tag(TimeInterval(15 * 60))
                            Text("30 minutes").tag(TimeInterval(30 * 60))
                            Text("1 hour").tag(TimeInterval(60 * 60))
                            Text("2 hours").tag(TimeInterval(2 * 60 * 60))
                            Text("4 hours").tag(TimeInterval(4 * 60 * 60))
                        }
                    Picker("Save for good every", selection: $settings.segmentDuration) {
                        Text("1 minute").tag(TimeInterval(60))
                        Text("2 minutes").tag(TimeInterval(120))
                        Text("5 minutes").tag(TimeInterval(300))
                    }
                    Toggle("Also keep the single pieces",
                           isOn: $settings.keepSegmentsAfterConcat)
                } header: {
                    Text("Recording")
                } footer: {
                    Text("If the iPhone ends Scribe in the middle of a recording, only what came after the last save is lost.")
                }

                calendarSection.id("naming")

                Section("Words") {
                    NavigationLink {
                        VocabularyEditor()
                    } label: {
                        LabeledContent("Names and words it should know") {
                            Text(settings.vocabulary.isEmpty
                                 ? "None"
                                 : "\(settings.vocabulary.terms.count)")
                        }
                    }
                }

                ChatGPTSettingsSection()

                Section("Storage") {
                    LabeledContent("Free on this iPhone", value: engine.diskGuard.formattedAvailable)
                    LabeledContent("Recordings", value: "\(engine.sessions.count)")
                }

                Section {
                    Picker("Appearance", selection: $settings.appearance) {
                        ForEach(AppearancePreference.allCases, id: \.self) { choice in
                            Text(choice.displayName).tag(choice)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("System is as the rest of your iPhone.")
                }
                // Anchored for the same reason the naming section is: this sits
                // below the fold, and the debug scroll flag is the only way to
                // photograph it without a UI test target.
                .id("appearance")

                AboutSection()
                }
                .listRowBackground(Palette.page.opacity(0.70))
            }
            .scrollContentBackground(.hidden).background { Wash() }
            .navigationTitle("Settings")
            .navigationDestination(isPresented: $isShowingVocabulary) {
                VocabularyEditor()
            }
            #if DEBUG
            // The same debug-launch mechanism the recordings list uses, for
            // the same reason: without a UI test target there is no other way
            // to photograph a section that is below the fold.
            //
            //   xcrun simctl launch <udid> com.scribe.mobile \
            //     -ScribeInitialTab settings -ScribeScrollToSetting naming
            .onAppear {
                if UserDefaults.standard.bool(forKey: "ScribeOpenVocabulary") {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(500))
                        isShowingVocabulary = true
                    }
                }
                guard let anchor = UserDefaults.standard.string(forKey: "ScribeScrollToSetting")
                else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    withAnimation { proxy.scrollTo(anchor, anchor: .top) }
                }
            }
            #endif
            }
        }
    }

    // MARK: Calendar

    /// Names a recording after the meeting it starts inside.
    ///
    /// The permission is requested from the switch and nowhere else. Asking at
    /// record time would put a system alert between the user and the start
    /// button, which is the one moment in this app where a delay costs
    /// something that cannot be recovered.
    private var calendarSection: some View {
        @Bindable var settings = settings

        return Section {
            Toggle("Name recordings from my calendar", isOn: Binding(
                get: { settings.calendarNaming },
                set: { wanted in
                    settings.calendarNaming = wanted
                    if wanted { Task { await engine.requestCalendarAccess() } }
                }))
            if settings.calendarNaming {
                LabeledContent("Calendar access") {
                    switch engine.calendarTitles.access {
                    case .granted:
                        Label("Granted", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Palette.ink).labelStyle(.titleAndIcon)
                    case .denied:
                        Label("Denied", systemImage: "xmark.circle.fill")
                            .foregroundStyle(Palette.ink).labelStyle(.titleAndIcon)
                    // "Add Only" reports as denied for this purpose, which is
                    // correct: it cannot read events, and saying so beats
                    // trying and quietly finding nothing.
                    case .restricted:
                        Label("Not allowed on this device", systemImage: "lock.fill")
                            .foregroundStyle(Palette.ink).labelStyle(.titleAndIcon)
                    case .notDetermined:
                        Label("Not asked yet", systemImage: "questionmark.circle")
                            .foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                    }
                }
                // Not offered when restricted: that is a device policy, and a
                // button that opens Settings to a switch the user cannot move
                // is worse than no button.
                if engine.calendarTitles.access == .denied {
                    Button("Open Settings") { Permissions.openSettings(.calendars) }
                }
                if engine.calendarTitles.access == .restricted {
                    Text("This iPhone does not let apps read the calendar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Names")
        } footer: {
            Text("A recording is named after the meeting in your calendar at that time. Without one, your Mac names it after what it was about. A name that you give is never changed.")
        }
    }
}

struct PermissionBadge: View {
    let status: PermissionStatus

    var body: some View {
        switch status {
        case .granted: Label("Granted", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Palette.ink).labelStyle(.titleAndIcon)
        case .denied: Label("Denied", systemImage: "xmark.circle.fill")
                .foregroundStyle(Palette.ink).labelStyle(.titleAndIcon)
        case .notDetermined: Label("Not asked yet", systemImage: "questionmark.circle")
                .foregroundStyle(.secondary).labelStyle(.titleAndIcon)
        case .unknown: Label("Unknown", systemImage: "questionmark.circle")
                .foregroundStyle(.secondary).labelStyle(.titleAndIcon)
        }
    }
}

/// Who made it, and where to read more.
@MainActor
struct AboutSection: View {
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0" }

    var body: some View {
        Section {
            LabeledContent("Version", value: version)
            Link("Scribe on GitHub", destination: URL(string: "https://github.com/BaselAbdul/Scribe")!)
            Link("Support Scribe", destination: URL(string: "https://github.com/BaselAbdul/Scribe#support-scribe")!)
            Link("Privacy", destination: URL(string: "https://github.com/BaselAbdul/Scribe/blob/main/PRIVACY.md")!)
        } header: { Text("About") } footer: {
            Text("Made by Basel AbdulMajid. © 2026. Free under the MIT licence. Uses whisper.cpp, © The ggml authors, also under the MIT licence.")
        }
    }
}

/// The user's Mac, and what it does for this phone.
struct MacSection: View {
    @Environment(MacLink.self) private var mac
    @State private var isForgetting = false

    var body: some View {
        Section {
            if let paired = mac.mac {
                LabeledContent("Paired with", value: paired.name)
                if let date = mac.lastSync { LabeledContent("Last in touch", value: date.formatted(.relative(presentation: .named))) }
                LabeledContent("Waiting to be sent", value: "\(mac.waiting)")
                Button("Send and Collect Now") { mac.sync(isAsked: true) }.disabled(mac.isWorking)
                if case .failed(let why) = mac.status { Text(why).font(.footnote).foregroundStyle(Palette.ink) }
                Button("Forget This Mac", role: .destructive) { isForgetting = true }
                    .confirmationDialog("Forget this Mac?", isPresented: $isForgetting, titleVisibility: .visible) { Button("Forget", role: .destructive) { mac.forget() } } message: { Text("Recordings already on your Mac stay there. New ones are no longer sent.") }
            } else { Text("On your Mac, open Scribe, choose Settings, then Intelligence, then Pair iPhone. Point this iPhone’s Camera at the code.") }
        } header: { Text("Your Mac") } footer: { Text("Recordings go over your own Wi-Fi, encrypted, and to nobody else.") }
    }
}
