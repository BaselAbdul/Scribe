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
                        Text("Input gain \(settings.micGain, format: .number.precision(.fractionLength(2)))")
                            .font(.caption)
                        Slider(value: $settings.micGain, in: 0...2)
                    }
                }

                Section {
                    Toggle("Transcribe automatically while recording",
                           isOn: $settings.liveTranscriptionEnabled)
                    Picker("Ambiguous script", selection: $settings.scriptPreference) {
                        ForEach(ScriptPreference.allCases, id: \.self) { preference in
                            Text(preference.displayName).tag(preference)
                        }
                    }
                } header: {
                    Text("Transcription")
                } footer: {
                    // Says why the default is off, rather than leaving the user
                    // to assume the feature is broken.
                    Text("Off by default on iPhone. iOS does not allow an app to "
                         + "use the GPU while it is in the background, so a live "
                         + "pass would stop the moment the screen locked. "
                         + "Transcribe from a recording's own screen instead, "
                         + "with Scribe open.")
                }

                Section {
                    Picker("Stop after", selection: Binding(
                        get: { settings.autoStopAfter ?? 0 },
                        set: { engine.setAutoStop($0 == 0 ? nil : $0) })) {
                            Text("Never").tag(TimeInterval(0))
                            Text("15 minutes").tag(TimeInterval(15 * 60))
                            Text("30 minutes").tag(TimeInterval(30 * 60))
                            Text("1 hour").tag(TimeInterval(60 * 60))
                            Text("2 hours").tag(TimeInterval(2 * 60 * 60))
                            Text("4 hours").tag(TimeInterval(4 * 60 * 60))
                        }
                    Picker("Segment length", selection: $settings.segmentDuration) {
                        Text("1 minute").tag(TimeInterval(60))
                        Text("2 minutes").tag(TimeInterval(120))
                        Text("5 minutes").tag(TimeInterval(300))
                    }
                    Toggle("Keep segment files after joining",
                           isOn: $settings.keepSegmentsAfterConcat)
                } header: {
                    Text("Recording")
                } footer: {
                    Text("Audio is written in segments and joined when you stop. "
                         + "Shorter segments lose less if iOS terminates Scribe "
                         + "while it is in the background, which it does without "
                         + "warning.")
                }

                calendarSection.id("naming")
                meetingDetectionSection

                Section("Recognition") {
                    NavigationLink {
                        VocabularyEditor()
                    } label: {
                        LabeledContent("Custom vocabulary") {
                            Text(settings.vocabulary.isEmpty
                                 ? "None"
                                 : "\(settings.vocabulary.terms.count)")
                        }
                    }
                }

                ChatGPTSettingsSection()

                Section("Storage") {
                    LabeledContent("Free space", value: engine.diskGuard.formattedAvailable)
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
                    Text("System follows the appearance in iOS Settings, including "
                         + "its automatic switch at sunset. Light and Dark override "
                         + "it for Scribe only.")
                }
                // Anchored for the same reason the naming section is: this sits
                // below the fold, and the debug scroll flag is the only way to
                // photograph it without a UI test target.
                .id("appearance")

                Section("Scripts") {
                    ForEach([TextScript.arabic, .devanagari], id: \.self) { script in
                        LabeledContent(script.displayName,
                                       value: TranscriptTypography.faceName(for: script)
                                            ?? "System font")
                    }
                }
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
                    Text("A profile or Screen Time restriction on this iPhone "
                         + "blocks calendar access. Recordings keep the date "
                         + "and time as their name.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Naming")
        } footer: {
            Text("A recording started inside a meeting takes that meeting's "
                 + "name. Scribe skips all-day events, ones you have declined "
                 + "and ones with no other guests, because those are not "
                 + "meetings — and if nothing fits it keeps the date and time "
                 + "rather than guessing. Renaming a recording yourself always "
                 + "wins.")
        }
    }

    // MARK: Meeting detection

    /// Says plainly that this is a Mac feature.
    ///
    /// A disabled switch would imply a permission the user could go and grant.
    /// There is none: iOS does not publish what other apps are doing with the
    /// microphone, and there is no background process an app could keep alive
    /// to watch if it did. Pointing at calendar naming is the useful half of
    /// the answer, because that is the counterpart that does work here.
    @ViewBuilder
    private var meetingDetectionSection: some View {
        if !MeetingDetection.isAppDetectionSupported {
            Section {
                Label("Not available on iPhone", systemImage: "macwindow")
                    .foregroundStyle(.secondary)
            } header: {
                Text("Detecting meetings")
            } footer: {
                Text("On a Mac, Scribe notices when Zoom, Teams or a browser "
                     + "opens the microphone and offers to record. iOS does not "
                     + "let an app see what other apps are doing with the "
                     + "microphone, and gives it no way to keep watching in the "
                     + "background, so there is nothing to switch on here. "
                     + "Calendar naming above is the closest thing on a phone.")
            }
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
