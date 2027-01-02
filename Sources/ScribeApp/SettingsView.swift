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
            case .chatGPT: "AI Apps"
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
                Toggle("Record my voice", isOn: Binding(
                    get: { engine.settings.micEnabled },
                    set: { engine.settings.micEnabled = $0 }))

                Picker("Microphone", selection: Binding(
                    get: { engine.settings.preferredMicDeviceUID },
                    set: { engine.settings.preferredMicDeviceUID = $0 }
                )) {
                    Text("The one my Mac uses").tag(String?.none)
                    ForEach(engine.inputDevices) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                }
                .disabled(!engine.settings.micEnabled)

                Slider(value: Binding(
                    get: { Double(engine.settings.micGain) },
                    set: { engine.settings.micGain = Float($0) }
                ), in: 0...2) {
                    Text("My volume")
                }
                .disabled(!engine.settings.micEnabled)
            }

            Section {
                Toggle("Record the others", isOn: Binding(
                    get: { engine.settings.systemAudioEnabled },
                    set: { engine.settings.systemAudioEnabled = $0 }))

                Slider(value: Binding(
                    get: { Double(engine.settings.systemAudioGain) },
                    set: { engine.settings.systemAudioGain = Float($0) }
                ), in: 0...2) {
                    Text("Their volume")
                }
                .disabled(!engine.settings.systemAudioEnabled)
            } footer: {
                Text("Your Mac's sound is how Scribe hears the others in a call. Each side is also saved by itself.")
                    .font(.sized(.caption)).foregroundStyle(.secondary)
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
                Picker("Stop by itself", selection: Binding(
                    get: { engine.settings.autoStopAfter },
                    set: { engine.settings.autoStopAfter = $0 }
                )) {
                    Text("Never").tag(TimeInterval?.none)
                    Text("After 15 minutes").tag(TimeInterval?.some(900))
                    Text("After 30 minutes").tag(TimeInterval?.some(1_800))
                    Text("After 1 hour").tag(TimeInterval?.some(3_600))
                    Text("After 2 hours").tag(TimeInterval?.some(7_200))
                }

                Picker("Save for good every", selection: Binding(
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
                    Text("Small files").tag(32_000)
                    Text("Standard").tag(64_000)
                    Text("Best").tag(128_000)
                }
                Toggle("Also keep the single pieces", isOn: Binding(
                    get: { engine.settings.keepSegmentsAfterConcat },
                    set: { engine.settings.keepSegmentsAfterConcat = $0 }))
            } footer: {
                Text("If your Mac loses power in the middle of a meeting, only what came after the last save is lost. A piece is put together with the rest when you stop.")
                    .font(.sized(.caption)).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Start and stop with Control-Option-Command-R", isOn: Binding(
                    get: { engine.settings.recordKey },
                    set: { engine.settings.recordKey = $0 }))
            } header: {
                Text("From any app")
            } footer: {
                Text("Option-Command-M marks a moment, also from any app. In the menu bar, Option-click the icon to start and stop, and right-click it for a menu.")
                    .font(.sized(.caption)).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Warns you below") {
                    Text(ByteCountFormatter.string(
                        fromByteCount: engine.settings.diskWarningBytes, countStyle: .file))
                }
                LabeledContent("Pauses below") {
                    Text(ByteCountFormatter.string(
                        fromByteCount: engine.settings.diskCriticalBytes, countStyle: .file))
                }
            } header: {
                Text("When the disk is nearly full")
            } footer: {
                Text("A full disk would end a recording. A pause does not.")
                    .font(.sized(.caption)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct TranscriptionSettings: View {

    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        Form {
            EarTestSection()
            Section {
                Toggle("Write while recording", isOn: Binding(
                    get: { engine.settings.liveTranscriptionEnabled },
                    set: { engine.settings.liveTranscriptionEnabled = $0 }))

                Picker("Listen to", selection: Binding(
                    get: { engine.settings.transcriptionSource },
                    set: { engine.settings.transcriptionSource = $0 }
                )) {
                    ForEach(AudioSource.allCases, id: \.self) { source in
                        Text(source.displayName).tag(source)
                    }
                }
            } footer: {
                Text("“Both sides” writes down the whole call. Choose one side only if you never want to read the other.")
                    .font(.sized(.caption)).foregroundStyle(.secondary)
            }

            Section {
                Picker("Written by", selection: Binding(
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
                    .font(.sized(.caption)).foregroundStyle(.secondary)
            }

            Section {
                Picker("Write Urdu and Hindi in", selection: Binding(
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
                    LabeledContent("Sentences before the language changes") {
                        Text("\(engine.settings.languageSwitchAgreements)")
                            .monospacedDigit()
                    }
                }
            } footer: {
                Text("Spoken Urdu and Hindi are mostly the same, so you choose the letters. It never changes the words. With more sentences before a change, Scribe follows you more slowly and makes fewer wrong turns.")
                    .font(.sized(.caption)).foregroundStyle(.secondary)
            }

            Section {
                DisclosureGroup("Speech models") {
                    ModelManagementView()
                        .padding(.vertical, 8)
                }
            } footer: {
                Text("Without one, Urdu and Hindi are written in Roman letters. With one, everything works without internet.")
                    .font(.sized(.caption)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
