import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// One meeting: what came of it, and every word that was said.
@MainActor
struct MeetingPage: View {
    enum Side: String, CaseIterable { case summary = "Summary", transcript = "Transcript" }

    var session: Session
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @Environment(\.meetingRequests) private var requests
    @State private var side = MeetingPage.firstSide
    static var firstSide = Side.summary
    @State private var naming: SessionPerson?
    @State private var newName = ""
    @State private var isReviewing = false
    @State private var target: TimeInterval?
    @State private var moments: [UnclearMoment] = []
    @State private var guesses: [String: NameSuggestion] = [:]
    @State private var notes: [Note] = []
    @Environment(\.isTight) private var isTight
    private var margin: CGFloat { isTight ? Space.large : Space.wide }

    /// What the unclear moments depend on. They are worked out from files, and so not each
    /// time something on the page is drawn.
    private struct MomentsKey: Hashable { var id: UUID, words: String, read: Date?, findings: Int }
    private var momentsKey: MomentsKey { .init(id: session.id, words: words, read: insights?.createdAt, findings: insights?.insights.count ?? 0) }

    private var insights: MeetingInsights? { assistant.insights[session.id] }
    private var words: String { knownWords(session.transcript) { TranscriptIndex.fingerprint(of: $0) } }
    private var model: MeetingPageModel {
        knownModel(ModelKey(session: session, insights: insights, stage: assistant.stage(of: session.id))) { MeetingPageModel.make(session: $0.session, insights: $0.insights, stage: $0.stage, fingerprint: words) }
    }
    private struct ModelKey: Equatable { var session: Session, insights: MeetingInsights?, stage: MeetingPageModel.Stage? }
    @State private var knownWords = Remembered<[TranscriptSegment], String>()
    @State private var knownModel = Remembered<ModelKey, MeetingPageModel>()

    var body: some View {
        VStack(spacing: 0) {
            header.frame(maxWidth: Space.readingWidth, alignment: .leading).padding(.horizontal, margin).padding(.top, Space.wide).padding(.bottom, Space.medium).frame(maxWidth: .infinity)
            ZStack(alignment: .top) {
                switch side {
                case .summary: ScrollView { summary.frame(maxWidth: Space.readingWidth).padding(.horizontal, margin).padding(.top, Space.medium).padding(.bottom, Space.huge).frame(maxWidth: .infinity) }
                case .transcript: MeetingTranscript(session: session, target: $target)
                }
                PlayerBar(session: session).padding(.top, Space.small).padding(.horizontal, Space.small)
            }
            .frame(minHeight: 0, maxHeight: .infinity)
        }
        .alert("Who is this?", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { person in
            TextField("Name", text: $newName)
            Button("Save Name") { assistant.name(person, newName, in: session.id) }
            Button("Cancel", role: .cancel) {}
        } message: { person in Text("\(guesses[person.id].map { $0.reason + " " } ?? "")The name is used for everything \(person.displayName) said in this meeting.") }
        .sheet(isPresented: $isReviewing) { ReviewSheet(session: session) }
        .task(id: momentsKey) {
            moments = insights == nil ? [] : assistant.moments(in: session)
            guesses = assistant.guesses(in: session)
            notes = NoteBook.load(from: engine.store.directory(for: session.id)).notes
            assistant.putIntoEnglish(first: session.id)
            assistant.looked(.meetingRead)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            Text(session.title).headline().lineLimit(3).textSelection(.enabled).accessibilityAddTraits(.isHeader)
            Text("\(session.createdAt.formatted(date: .complete, time: .shortened)), \(spokenLength(session.duration))").quiet()
            if let people = session.people, !people.isEmpty { peopleRow(people) }
            HStack(spacing: Space.small) {
                Picker("Show", selection: $side) { ForEach(Side.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: Space.small)
                Button("Play", systemImage: "play.fill") { assistant.player.play(from: 0, of: session, in: engine.store, isRecording: engine.state.isActive) }
                    .fixedSize().disabled(engine.state.isActive || session.tracks.isEmpty)
                    .help(engine.state.isActive ? "Stop recording to listen, or the sound would be recorded too." : "Play this meeting")
                // In a narrow window it is under More, where it always is as well.
                if !isTight { Button("Ask", systemImage: "questionmark.bubble") { assistant.askAbout(session.id) }.fixedSize().disabled(session.transcript.isEmpty).help("Ask something about this meeting") }
                // Everybody knows these two by their symbols.
                ShareMenu(session: session).environment(\.isTight, true)
                Menu { MeetingMenu(session: session) } label: { Image(systemName: "ellipsis").frame(width: 16, height: 16) }.menuStyle(.button).buttonStyle(.bordered).menuIndicator(.hidden).help("More for this meeting").accessibilityLabel("More for this meeting").fixedSize()
            }
            .controlSize(.large).labelStyle(.roomy)
        }
    }

    private func peopleRow(_ people: [SessionPerson]) -> some View {
        FlowLayout(spacing: 6) {
            ForEach(people) { person in
                let guess = person.name == nil && !person.isUser ? guesses[person.id] : nil
                HStack(spacing: 5) {
                    Button {
                        newName = person.name ?? guess?.name ?? ""
                        naming = person
                    } label: {
                        HStack(spacing: 5) {
                            PersonMark(person)
                            Text(person.displayName)
                            if person.name == nil && !person.isUser { Text(guess.map { "Is this \($0.name)?" } ?? "Name…").foregroundStyle(Palette.ink) }
                        }
                        .frame(minHeight: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(person.isUser)
                    .help(person.isUser ? "This is you" : guess?.reason ?? "Say who this is")
                    if let guess {
                        Button("Yes, this is \(guess.name)", systemImage: "checkmark.circle.fill") { assistant.name(person, guess.name, in: session.id) }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Palette.ink).frame(minWidth: 24, minHeight: 26).contentShape(Rectangle())
                            .help("\(guess.reason) Press if that is right.")
                    }
                }
                .font(.sized(12)).padding(.horizontal, 10)
                .background(Palette.page.opacity(0.8), in: Capsule())
                .overlay { Capsule().strokeBorder(Palette.line.opacity(0.10), lineWidth: 1) }
            }
        }
    }

    // MARK: Summary

    private var summary: some View {
        let model = model
        // Lazy: a long meeting has dozens of findings, and only the first few are on the screen.
        return LazyVStack(alignment: .leading, spacing: Space.large) {
            SampleBanner(session: session)
            stageCard(model)
            if !model.brief.isEmpty {
                BriefCard(lines: model.brief, note: "Written on this Mac from \(insights?.insights.count ?? 0) findings, each checked against what was said. Play the line before you rely on it.",
                          coverage: model.coverage) { time in target = time; side = .transcript }
            }
            if !notes.isEmpty { NotesCard(notes: notes, filled: insights?.notes, actions: assistant.actions(for: session)) }
            if !moments.isEmpty {
                Banner(symbol: "ear.trianglebadge.exclamationmark", tint: Palette.ink, text: moments.count == 1 ? "One moment was not clear" : "\(moments.count) moments were not clear",
                       detail: "Listen, choose what was said, and the summary is put right.") {
                    Button(moments.count == 1 ? "Settle It" : "Settle Them") { isReviewing = true }
                }
                .padding(.horizontal, -Space.large)
            }
            if model.outline.count > 1 { OutlineCard(model.outline) { time in target = time; side = .transcript } }
            SecondOpinionCard(session: session)
            ForEach(model.sections) { InsightSection($0, actions: assistant.actions(for: session)) }
            ForEach(model.folds) { FoldedSection($0, actions: assistant.actions(for: session)) }
            if model.outline.isEmpty, !model.alsoDiscussed.isEmpty {
                VStack(alignment: .leading, spacing: Space.small) {
                    Label("Also discussed", systemImage: "text.bubble").sectionTitle()
                    ForEach(model.alsoDiscussed, id: \.self) { Text($0).font(.sized(14)) }
                    Text("Nothing was decided or promised about these.").quiet()
                }
                .card()
            }
        }
    }

    @ViewBuilder private func stageCard(_ model: MeetingPageModel) -> some View {
        switch model.stage {
        case .ready: EmptyView()
        case .notRead:
            VStack(alignment: .leading, spacing: Space.large) {
                Text(model.stage.sentence).font(.sized(14)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                Button("Read This Meeting") { assistant.understand(session.id) }.buttonStyle(.ink).controlSize(.large)
            }
            .card(isUnderstood: true, padding: Space.wide)
        case .noTranscript:
            VStack(alignment: .leading, spacing: Space.large) {
                Text(model.stage.sentence).font(.sized(14))
                if !session.tracks.isEmpty {
                    Button("Write It Down") { Task { await engine.transcribeSession(session.id) } }.buttonStyle(.ink).controlSize(.large)
                        .disabled(engine.state != .idle || engine.transcription.state != .idle)
                }
            }
            .card(padding: Space.wide)
        case .reading(let fraction, let label):
            VStack(alignment: .leading, spacing: Space.medium) {
                HStack {
                    Text(label).font(.sized(14, weight: .medium))
                    Spacer()
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)))).quiet().monospacedDigit()
                    Button("Stop") { assistant.stopReading(session.id) }
                }
                ProgressView(value: fraction)
                Text("You can carry on working. It gets out of the way if you start recording.").quiet()
            }
            .card(isUnderstood: true, isWorking: true)
        case .waiting:
            HStack { Label(model.stage.sentence, systemImage: "clock"); Spacer(); Button("Cancel") { assistant.stopReading(session.id) } }.font(.sized(14)).card()
        case .failed(let why):
            VStack(alignment: .leading, spacing: Space.medium) {
                Label(why, systemImage: "exclamationmark.circle").font(.sized(14)).fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { assistant.understand(session.id) }
            }
            .card()
        case .unproven:
            VStack(alignment: .leading, spacing: Space.medium) {
                Label(model.stage.sentence, systemImage: "questionmark.circle").font(.sized(14)).fixedSize(horizontal: false, vertical: true)
                Button("Look Again") { assistant.understand(session.id) }
            }
            .card()
        case .outOfDate:
            HStack { Label(model.stage.sentence, systemImage: "arrow.triangle.2.circlepath"); Spacer(); Button("Read It Again") { assistant.understand(session.id) } }.font(.sized(14)).card()
        }
    }
}

/// Out of Scribe, by the user's own hand.
///
/// A sheet and not a menu of menus. Each of these is a decision about somebody's words
/// leaving this window, and each has room here to say where they go.
@MainActor
struct ShareMenu: View {
    var session: Session
    @State private var isOpen = false

    var body: some View {
        Button("Share", systemImage: "square.and.arrow.up") { isOpen = true }.fixedSize()
            .help("Send this meeting somewhere, or save it as a file")
            .sheet(isPresented: $isOpen) { ShareSheet(session: session) }
    }
}

@MainActor
struct ShareSheet: View {
    var session: Session
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String?
    @State private var pasting: InsightAuthor?

    private var found: MeetingInsights? { assistant.insights[session.id].flatMap { $0.insights.contains { !$0.isDismissed } ? $0 : nil } }
    private var findings: [String] { (found?.insights ?? []).filter { !$0.isDismissed && $0.isProminent }.map { "\($0.kind.rawValue): \($0.text)" } }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            Text("Share this meeting").font(.sized(22, weight: .semibold, design: .serif))
            VStack(spacing: 0) {
                row("envelope", "Follow up", "A message to everyone who was there, for you to change and send.") {
                    Button("Write…") {
                        guard let found else { return }
                        draft = FollowUp.draft(title: session.title, date: session.createdAt, insights: found, people: session.people ?? [], yourName: assistant.memory.yourName ?? NSFullUserName())
                    }
                    .disabled(found == nil)
                }
                Divider()
                if ChatGPTHandoff.isClaudeAvailable {
                    row("bubble.left.and.text.bubble.right", "Claude", "Opens Claude with the words of this meeting. You press send.") { ChatGPTHandoffMenu(session: session, destination: .claudeApp, findings: findings) }
                    Divider()
                }
                row("bubble.left.and.text.bubble.right", "ChatGPT", "Opens ChatGPT with the words of this meeting. You press send.") { ChatGPTHandoffMenu(session: session, findings: findings) }
                Divider()
                row("doc.on.clipboard", "Bring an answer back", "Copy the whole answer, then paste it here. Only what was really said is taken in.") {
                    Menu("Paste From") { Button("Claude") { paste(.claude) }; Button("ChatGPT") { paste(.chatGPT) } }.fixedSize().disabled(found == nil)
                }
                Divider()
                row("link", "Connected AI apps", "Lets Claude and ChatGPT read this meeting when you ask them about it. Off until you turn it on.") {
                    Toggle("Let them read this", isOn: Binding(get: { assistant.isShared(session.id) }, set: { assistant.share(session, $0) })).labelsHidden().toggleStyle(.ink).fixedSize().disabled(session.transcript.isEmpty)
                }
                Divider()
                row("square.and.arrow.down", "Save as a file", "The words, the sound, or everything.") { SessionExportMenu(session: session) { exportTranscript(session, as: $0, engine: engine) } }
            }
            .padding(.horizontal, Space.large).background(Palette.page, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).controlSize(.large) }
        }
        .padding(Space.wide).frame(width: 560).background(Palette.ground)
        .sheet(isPresented: Binding(get: { draft != nil }, set: { if !$0 { draft = nil } })) { if let draft { FollowUpSheet(title: session.title, text: draft) } }
    }

    private func paste(_ author: InsightAuthor) {
        assistant.bringBack(NSPasteboard.general.string(forType: .string) ?? "", from: author, into: session)
        dismiss()
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: Space.medium) {
            Image(systemName: symbol).font(.sized(17)).foregroundStyle(Palette.quiet).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sized(14, weight: .medium))
                Text(detail).quiet().fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.medium)
            control()
        }
        .padding(.vertical, Space.medium)
    }
}

/// A message to read, change and take away. There is no Send, on purpose.
@MainActor
struct FollowUpSheet: View {
    var title: String
    @State var text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            Text("Follow up").font(.sized(22, weight: .semibold, design: .serif))
            TextEditor(text: $text).font(.sized(14)).lineSpacing(4).scrollContentBackground(.hidden).padding(Space.medium)
                .background(Palette.page, in: RoundedRectangle(cornerRadius: Radius.inner))
            Text("Nothing is sent from here. Copy it, or open it in Mail and send it yourself.").quiet()
            HStack {
                Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open in Mail") {
                    var link = URLComponents()
                    link.scheme = "mailto"
                    link.queryItems = [URLQueryItem(name: "subject", value: title), URLQueryItem(name: "body", value: text)]
                    if let url = link.url { NSWorkspace.shared.open(url) }
                    dismiss()
                }
                Button("Copy") { Assistant.copy(text); dismiss() }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(Space.wide).frame(width: 560, height: 520).background(Palette.ground)
    }
}

/// What is playing, floating over what is being read.
@MainActor
struct PlayerBar: View {
    var session: Session
    @Environment(Assistant.self) private var assistant
    @State private var drag: TimeInterval?

    var body: some View {
        let player = assistant.player
        VStack(spacing: Space.small) {
            if player.playing?.session == session.id {
                HStack(spacing: Space.medium) {
                    Button(player.isPaused ? "Play" : "Pause", systemImage: player.isPaused ? "play.fill" : "pause.fill") { player.togglePause() }
                        .labelStyle(.iconOnly).buttonStyle(.plain).font(.sized(15)).frame(width: 28, height: 28).contentShape(Rectangle())
                        .keyboardShortcut(.space, modifiers: []).help(player.isPaused ? "Play" : "Pause")
                    Text(formatDuration(drag ?? player.position)).font(.sized(12, weight: .medium)).monospacedDigit().frame(width: 52, alignment: .trailing)
                    Slider(value: Binding(get: { drag ?? player.position }, set: { drag = $0 }), in: 0...max(1, session.duration)) { isDragging in
                        if !isDragging, let time = drag { player.seek(to: time); drag = nil }
                    }
                    .controlSize(.small).frame(minWidth: 60, idealWidth: 240, maxWidth: 240).accessibilityLabel("Position")
                    Text(formatDuration(session.duration)).font(.sized(12)).monospacedDigit().foregroundStyle(Palette.quiet)
                    Button("Stop", systemImage: "xmark") { player.stop() }.labelStyle(.iconOnly).buttonStyle(.plain).frame(width: 28, height: 28).contentShape(Rectangle()).help("Stop")
                }
                .padding(.horizontal, Space.medium).padding(.vertical, 6)
                .floatingGlass()
                .transition(.opacity)
            }
            if let problem = player.problem {
                HStack(spacing: Space.medium) {
                    Label(problem, systemImage: "speaker.slash").font(.sized(13))
                    Button("OK") { player.dismissProblem() }
                }
                .padding(.horizontal, Space.large).padding(.vertical, Space.small).floatingGlass()
            }
        }
        .animation(.easeOut(duration: 0.15), value: player.playing?.session)
    }
}
