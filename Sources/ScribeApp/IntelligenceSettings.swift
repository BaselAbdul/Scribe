import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeTranscribe
import ScribeUI
import SwiftUI

/// What Scribe understands with, what it may do, and what may leave this Mac.
@MainActor
struct IntelligenceSettings: View {
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var improving = ModelFetcher(.improving)
    @State private var hearing = ModelSet.hearing.map { ModelFetcher($0) }

    var body: some View {
        @Bindable var assistant = assistant
        @Bindable var settings = engine.settings
        Form {
            Section {
                HStack(alignment: .firstTextBaseline) {
                    Label { Text(assistant.health?.explanation ?? "Checking").fixedSize(horizontal: false, vertical: true) } icon: {
                        Image(systemName: assistant.health == .ready ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(Palette.ink)
                    }
                    Spacer()
                    Button("Check Again") { Task { await assistant.checkHealth(); assistant.thinking.poke() } }
                }
                if case .modelMissing? = assistant.health {
                    HStack {
                        if let progress = assistant.readerProgress { ProgressView(value: progress).tint(Palette.ink); Text("\(Int(progress * 100))%").quiet().monospacedDigit(); Button("Cancel") { assistant.cancelReader() } } else {
                            Text(assistant.readerProblem ?? "7.7 GB from ollama.com, once.").quiet(); Spacer(); Button("Download") { assistant.downloadReader() }
                        }
                    }
                }
                if assistant.health == .notRunning, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.ollama") {
                    Button("Open Ollama") { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
                }
            } header: { Text("The model on this Mac") } footer: {
                Text("Meetings are read by Gemma 4, which runs in Ollama on this Mac. It works with no internet, and gives its memory back when it is finished.").quiet()
            }

            Section {
                Toggle("Read meetings when they end", isOn: Binding(get: { assistant.memory.policy.allowed(.analyse) == .automatic }, set: { assistant.memory.policy.set(.analyse, $0 ? .automatic : .off) }))
                Toggle("Improve transcripts after each meeting", isOn: Binding(get: { settings.deepTranscript == .automatic }, set: { settings.deepTranscript = $0 ? .automatic : .off }))
                    .disabled(engine.deepTranscripts?.isAvailable != true)
                if engine.deepTranscripts?.canBeMadeAvailable == true {
                    ModelDownloadRow(title: "Models for improving", detail: "A second recogniser, and models that tell people apart and remove echo.", fetcher: improving) { engine.deepTranscripts?.lookForModels() }
                }
                if let hearing, !hearing.isInstalled {
                    ModelDownloadRow(title: "The ear for two languages", detail: "Hears Urdu, Hindi and English mixed in one sentence, with far fewer mistakes.", fetcher: hearing)
                }
            } header: { Text("After a meeting") } footer: {
                Text("Improving listens to the meeting a second time, much more carefully, and tells people apart. It takes about a quarter of the length of the meeting, waits while the battery is low, and stops as soon as you record.").quiet()
            }

            Section {
                Toggle("Offer a reminder for what you promised", isOn: Binding(get: { assistant.memory.policy.allowed(.addReminder) > .off }, set: { assistant.memory.policy.set(.addReminder, $0 ? .askFirst : .off) }))
            } header: { Text("What Scribe may do for you") } footer: {
                Text("A reminder is added when you press Add, and never by itself. Scribe never sends a message and never deletes anything of yours. There is no setting for either, because it has no way to do them.").quiet()
            }

            let taste = assistant.taste
            if !taste.isEmpty {
                Section {
                    LabeledContent("\(taste.unimportant.count) put aside, \(taste.kept.count) ticked") { Button("Forget These") { assistant.forgetTaste() } }
                } header: { Text("What Scribe has learned") } footer: {
                    Text("When you mark a finding as not important, or tick it, the next meetings are sorted with that in mind. It only decides what is shown first. Nothing is hidden for good, and it stays on this Mac.").quiet()
                }
            }

            Section {
                Toggle("Recognise people I have named", isOn: Binding(get: { assistant.memory.remembersVoices }, set: { assistant.setRemembersVoices($0) })).disabled(engine.deepTranscripts?.isAvailable != true)
                ForEach(assistant.voices.names, id: \.self) { name in LabeledContent(name) { Button("Forget Voice") { assistant.forgetVoice(name) } } }
            } header: { Text("Voices") } footer: {
                Text("Scribe keeps a voice print of people you name, on this Mac only, and asks “Is this Rishi?” when it hears one again. A voice print is personal data about them, and where you live they may have to agree to it. Turning this off deletes every one.").quiet()
            }
            Section {
                Toggle("Show meetings and promises in Spotlight", isOn: Binding(get: { assistant.memory.isInSpotlight }, set: { assistant.memory.isInSpotlight = $0; assistant.refreshSpotlight() }))
            } header: { Text("Part of your Mac") } footer: {
                Text("Spotlight gets the names of your meetings, their short summaries and open promises. It never gets what was said. You can also say “Record this meeting with Scribe” to Siri, and use Scribe in Shortcuts.").quiet()
            }
            PhoneSettings()
            OlderMeetings()
            ConnectorSettings()
            ActivityList()
            UpdateSection()
        }
        .formStyle(.grouped)
        .task { await assistant.checkHealth() }
        .onAppear { engine.deepTranscripts?.lookForModels(); improving.look(); hearing?.look() }
    }

}

/// The meetings from before Scribe could do any of this.
@MainActor
struct OlderMeetings: View {
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var asking: Job?

    enum Job: Identifiable { case read, improve, repair; var id: Self { self } }

    /// Asked of the disk once and not each time this is drawn.
    @State private var improvable: [Session] = []

    private func findImprovable() -> [Session] {
        engine.sessions.filter { session in
            !session.isAlwaysListening && session.duration >= 60 && !session.tracks.isEmpty
                && !FileManager.default.fileExists(atPath: engine.store.directory(for: session.id).appendingPathComponent("deep-transcript.json").path)
        }
    }

    var body: some View {
        let unread = assistant.unread, oneSided = engine.oneSidedSessions
        Section {
            row("\(unread.count) not read yet", "Read Them", unread.isEmpty || !assistant.thinking.pending.isEmpty) { asking = .read }
            row("\(improvable.count) could have a better transcript", "Improve Them", improvable.isEmpty || engine.deepTranscripts?.isAvailable != true) { asking = .improve }
            if !oneSided.isEmpty { row("\(oneSided.count) are missing your own voice", "Repair Them", engine.bulkProgress != nil) { asking = .repair } }
        } header: { Text("Older meetings") } footer: { Text("These run one after another in the background, stop when you record, and can be stopped at any time.").quiet() }
        .task(id: engine.sessions.count) { improvable = findImprovable() }
        .confirmationDialog(title, isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), titleVisibility: .visible, presenting: asking) { job in
            Button("Start") {
                switch job {
                case .read: assistant.understandRecent(unread.count)
                case .improve: for session in improvable { engine.deepTranscripts?.enqueue(session.id, asked: true) }
                case .repair: engine.startBulkRetranscription()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { job in Text(message(job)) }
    }

    private func row(_ text: String, _ title: String, _ isOff: Bool, _ action: @escaping () -> Void) -> some View {
        LabeledContent(text) { Button(title, action: action).disabled(isOff) }
    }

    private var title: String {
        switch asking {
        case .read: "Read \(assistant.unread.count) meetings?"
        case .improve: "Improve \(improvable.count) transcripts?"
        default: "Repair \(engine.oneSidedSessions.count) transcripts?"
        }
    }

    private func message(_ job: Job) -> String {
        let sessions = job == .read ? assistant.unread : job == .improve ? improvable : engine.oneSidedSessions
        let share = job == .read ? 0.3 : job == .improve ? 0.25 : 1.0
        let time = spokenLength(max(60, sessions.reduce(0) { $0 + $1.duration } * share))
        return "This takes about \(time) altogether." + (job == .read ? "" : " Every transcript that is replaced is kept as a file beside its recording.")
    }
}

/// Lets Claude and ChatGPT read the meetings the user has chosen, and nothing else.
@MainActor
struct ConnectorSettings: View {
    @Environment(Assistant.self) private var assistant
    @State private var showing: ConnectorInstaller.App?
    @State private var message: String?
    @State private var version = 0

    static var command: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/scribe-connector").path }

    var body: some View {
        let _ = version
        Section {
            ForEach(ConnectorInstaller.App.allCases, id: \.self) { app in
                let installer = ConnectorInstaller(app: app, command: Self.command)
                LabeledContent {
                    if installer.isConnected {
                        Button("Disconnect") { run { try installer.disconnect() } after: { "\(app.name) can no longer read your meetings. Restart it to finish." } }
                    } else { Button("Connect…") { showing = app } }
                } label: {
                    Text(app.name)
                    Text(installer.isConnected ? "Can read the meetings you share" : "Not connected").quiet()
                }
            }
            if let message { Text(message).font(.sized(12)).foregroundStyle(Palette.quiet).fixedSize(horizontal: false, vertical: true) }
            LabeledContent("Meetings shared") { Text("\(assistant.shelf.list().count)") }
        } header: { Text("Claude and ChatGPT") } footer: {
            Text("They can read only the meetings you share, one by one, from a meeting’s Share menu. They get the words and never the sound. Whatever they read is sent to Anthropic or OpenAI by those apps.").quiet()
        }
        .sheet(item: $showing) { app in
            let installer = ConnectorInstaller(app: app, command: Self.command)
            VStack(alignment: .leading, spacing: Space.large) {
                Text("Connect \(app.name)").font(.sized(22, weight: .semibold, design: .serif))
                Text("This adds Scribe to \(app.name)’s own settings file. A copy of the file is kept first, and the rest of it is not touched. These lines are added:").font(.sized(14)).fixedSize(horizontal: false, vertical: true)
                Text(installer.lines).font(.sized(12, design: .monospaced)).textSelection(.enabled).padding(Space.medium).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.line.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.inner))
                Text(installer.config.path(percentEncoded: false)).quiet().textSelection(.enabled)
                HStack {
                    Button("Cancel", role: .cancel) { showing = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Copy the Lines") { Assistant.copy(installer.lines) }
                    Button("Connect") { showing = nil; run { try installer.connect() } after: { "Connected. Restart \(app.name) to finish." } }
                        .buttonStyle(.ink).disabled(!FileManager.default.isExecutableFile(atPath: Self.command))
                }
                .controlSize(.large)
            }
            .padding(Space.wide).frame(width: 560).background(Palette.ground)
        }
    }

    private func run(_ change: () throws -> Void, after: () -> String) {
        do { try change(); message = after() } catch { message = (error as? ConnectorInstaller.Failure)?.explanation ?? error.localizedDescription }
        version += 1
    }
}

extension ConnectorInstaller.App: Identifiable { public var id: Self { self } }
