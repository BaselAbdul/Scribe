import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// A row of glass tabs over the page.
///
/// It was a row of tabs once before, and given up: at eight pages the names were cut to stubs.
/// `GlassTabs` never cuts a name. Where they do not fit it shows pictures, and the name of the
/// chosen one. What followed was a list beside the sidebar, and two lists next to each other
/// were more to look at than the settings themselves.
struct SettingsView: View {

    /// The panes, from left to right. An enum, so
    /// that the label, the icon and the view that goes with them stay together.
    private enum Pane: String, CaseIterable, Identifiable {
        case intelligence, audio, recording, listening, meetings
        case screen, transcription, vocabulary, chatGPT
        case storage, permissions

        var id: Self { self }

        var title: String {
            switch self {
            case .intelligence: "Intelligence"
            case .permissions: "Permissions"
            case .audio: "Audio"
            case .recording: "Recording"
            case .listening: "Always Listening"
            case .meetings: "Finding Meetings"
            case .screen: "Screen"
            case .transcription: "Transcription"
            case .vocabulary: "Vocabulary"
            case .chatGPT: "ChatGPT"
            case .storage: "Storage"
            }
        }

        var symbol: String {
            switch self {
            case .intelligence: "sparkles"
            case .permissions: "lock.shield"
            case .audio: "waveform"
            case .recording: "record.circle"
            case .listening: "ear"
            case .meetings: "video"
            case .screen: "text.viewfinder"
            case .transcription: "text.bubble"
            case .vocabulary: "character.book.closed"
            case .chatGPT: "arrow.up.forward.app"
            case .storage: "externaldrive"
            }
        }
    }

    /// Where this view is being shown. It appears twice: as the ⌘, window, and
    /// as the main window's Settings pane, and the two want different chrome.
    enum Presentation {
        case window
        case embedded
    }

    var presentation: Presentation = .window

    @Environment(RecordingEngine.self) private var engine

    /// Backed by the setting so Settings reopens where it was left.
    private var selection: Binding<Pane> {
        Binding(get: { Pane(rawValue: engine.settings.settingsPane) ?? .intelligence },
                set: { engine.settings.settingsPane = $0.rawValue })
    }

    var body: some View {
        switch presentation {
        case .window:
            content
                .background { Wash() }
                .navigationTitle(selection.wrappedValue.title)
                // Wide enough for every name, and for the prose under the settings to be set as
                // paragraphs rather than as a column of two-word lines.
                .frame(minWidth: 660, idealWidth: 860, minHeight: 440, idealHeight: 600)
        // The main window has its size, its background and its title already.
        case .embedded: content
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            GlassTabs(Pane.allCases.map { GlassTab($0, title: $0.title, symbol: $0.symbol) }, chosen: selection.wrappedValue) { page in
                if page != selection.wrappedValue { selection.wrappedValue = page }
            }
            .padding(.horizontal, Space.medium).padding(.top, presentation == .window ? Space.medium : 4).zIndex(1)
            // No wider than is good to read, with the scroll bar still at the window's edge.
            GeometryReader { space in
                pane.scrollContentBackground(.hidden)
                    .contentMargins(.horizontal, max(0, (space.size.width - 820) / 2), for: .scrollContent)
            }
        }
    }

    @ViewBuilder
    private var pane: some View {
        switch selection.wrappedValue {
        case .intelligence: IntelligenceSettings()
        case .permissions: PermissionsPane()
        case .audio: AudioSettings()
        case .recording: RecordingSettings()
        case .listening: AlwaysListeningSettings()
        case .meetings: MeetingDetectionSettings()
        case .screen: ScreenTextSettings()
        case .transcription: TranscriptionSettings()
        case .vocabulary: VocabularySettings()
        case .chatGPT: ChatGPTSettings()
        case .storage: StorageSettings()
        }
    }
}

struct AudioSettings: View {

    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        Form {
            Section {
                Toggle("Record microphone", isOn: Binding(
                    get: { engine.settings.micEnabled },
                    set: { engine.settings.micEnabled = $0 }))

                Picker("Input device", selection: Binding(
                    get: { engine.settings.preferredMicDeviceUID },
                    set: { engine.settings.preferredMicDeviceUID = $0 }
                )) {
                    Text("System default").tag(String?.none)
                    ForEach(engine.inputDevices) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                }
                .disabled(!engine.settings.micEnabled)

                Slider(value: Binding(
                    get: { Double(engine.settings.micGain) },
                    set: { engine.settings.micGain = Float($0) }
                ), in: 0...2) {
                    Text("Microphone level")
                }
                .disabled(!engine.settings.micEnabled)
            }

            Section {
                Toggle("Record system audio", isOn: Binding(
                    get: { engine.settings.systemAudioEnabled },
                    set: { engine.settings.systemAudioEnabled = $0 }))

                Slider(value: Binding(
                    get: { Double(engine.settings.systemAudioGain) },
                    set: { engine.settings.systemAudioGain = Float($0) }
                ), in: 0...2) {
                    Text("System audio level")
                }
                .disabled(!engine.settings.systemAudioEnabled)
            } footer: {
                Text("System audio captures the other participants in a call. "
                     + "Both sources are also saved as separate files, so either "
                     + "can be recovered on its own.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { engine.refreshInputDevices() }
    }
}

struct RecordingSettings: View {

    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        Form {
            Section {
                // `nil`, not zero, is what the engine reads as "no timer": it
                // schedules an auto-stop only when a limit is present.
                Picker("Auto-stop", selection: Binding(
                    get: { engine.settings.autoStopAfter },
                    set: { engine.settings.autoStopAfter = $0 }
                )) {
                    Text("Off").tag(TimeInterval?.none)
                    Text("After 15 minutes").tag(TimeInterval?.some(900))
                    Text("After 30 minutes").tag(TimeInterval?.some(1_800))
                    Text("After 1 hour").tag(TimeInterval?.some(3_600))
                    Text("After 2 hours").tag(TimeInterval?.some(7_200))
                }

                Picker("Segment length", selection: Binding(
                    get: { engine.settings.segmentDuration },
                    set: { engine.settings.segmentDuration = $0 }
                )) {
                    Text("1 minute").tag(TimeInterval(60))
                    Text("5 minutes").tag(TimeInterval(300))
                    Text("10 minutes").tag(TimeInterval(600))
                }
                Picker("Quality", selection: Binding(
                    get: { engine.settings.bitRatePerSource },
                    set: { engine.settings.bitRatePerSource = $0 }
                )) {
                    Text("Voice (32 kbps)").tag(32_000)
                    Text("Standard (64 kbps)").tag(64_000)
                    Text("High (128 kbps)").tag(128_000)
                }
                Toggle("Keep individual segments after joining", isOn: Binding(
                    get: { engine.settings.keepSegmentsAfterConcat },
                    set: { engine.settings.keepSegmentsAfterConcat = $0 }))
            } footer: {
                Text("With auto-stop off, a recording runs until you stop it. "
                     + "Audio is written in rolling segments so a crash costs at "
                     + "most the last segment. They are joined losslessly when "
                     + "you stop.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Warn below") {
                    Text(ByteCountFormatter.string(
                        fromByteCount: engine.settings.diskWarningBytes, countStyle: .file))
                }
                LabeledContent("Pause below") {
                    Text(ByteCountFormatter.string(
                        fromByteCount: engine.settings.diskCriticalBytes, countStyle: .file))
                }
            } header: {
                Text("Disk guard")
            } footer: {
                Text("Recording pauses rather than failing when the disk is nearly full.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct TranscriptionSettings: View {

    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        Form {
            Section {
                Toggle("Transcribe while recording", isOn: Binding(
                    get: { engine.settings.liveTranscriptionEnabled },
                    set: { engine.settings.liveTranscriptionEnabled = $0 }))

                Picker("Transcribe from", selection: Binding(
                    get: { engine.settings.transcriptionSource },
                    set: { engine.settings.transcriptionSource = $0 }
                )) {
                    ForEach(AudioSource.allCases, id: \.self) { source in
                        Text(source.displayName).tag(source)
                    }
                }
            } footer: {
                Text("The microphone track is the default rather than the mix: the mix "
                     + "carries system audio at whatever level you set, and the other "
                     + "participants coming back out of your speakers makes a "
                     + "recogniser's job harder, not easier.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Picker("Engine", selection: Binding(
                    get: { engine.settings.transcriptionEngine },
                    set: { engine.settings.transcriptionEngine = $0 }
                )) {
                    ForEach(TranscriptionEngineChoice.allCases, id: \.self) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
            } footer: {
                // Read from the selected case rather than spelled out three
                // times here, so the trade-off the user is looking at is the
                // one the engine actually documents.
                Text(engine.settings.transcriptionEngine.explanation)
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Picker("Script for ambiguous speech", selection: Binding(
                    get: { engine.settings.scriptPreference },
                    set: { engine.settings.scriptPreference = $0 }
                )) {
                    ForEach(ScriptPreference.allCases, id: \.self) { pref in
                        Text(pref.displayName).tag(pref)
                    }
                }

                Stepper(value: Binding(
                    get: { engine.settings.languageSwitchAgreements },
                    set: { engine.settings.languageSwitchAgreements = $0 }
                ), in: 1...4) {
                    LabeledContent("Utterances before a language switch") {
                        Text("\(engine.settings.languageSwitchAgreements)")
                            .monospacedDigit()
                    }
                }
            } footer: {
                Text("Hindi and Urdu are largely the same spoken language written in "
                     + "different scripts, so this is the tiebreak for speech that is "
                     + "genuinely either — not a translation setting, and it never "
                     + "changes the words. Requiring more agreeing utterances makes the "
                     + "language less twitchy but slower to follow you mid-sentence.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                DisclosureGroup("Whisper models") {
                    ModelManagementView()
                        .padding(.vertical, 8)
                }
            } footer: {
                Text("Native Nastaliq and Devanagari need a downloaded model. "
                     + "Everything runs offline once one is installed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
