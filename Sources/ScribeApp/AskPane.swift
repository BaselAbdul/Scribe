import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeTranscribe
import ScribeUI
import SwiftUI

/// One box. Typing finds the words; Return answers the question.
@MainActor
struct AskPane: View {
    enum Stage: Equatable { case none, asking, answered(Answer), listed(StandingQuestion), failed(String) }

    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var text = ""
    @State private var asked = ""
    @State private var hits: [TranscriptSearchHit] = []
    @State private var stage = Stage.none
    @State private var work: Task<Void, Never>?
    @State private var only: UUID?
    /// Moments that sound like what was asked, when somebody had them listened for.
    @State private var heard: [MeaningIndex.Place] = []
    @State private var isListening = false
    @State private var meaning = ModelFetcher(.meaning)
    /// What was asked before, so that "and what did we decide then?" can be understood.
    @State private var earlier: [(question: String, answer: Answer)] = []
    @FocusState private var isTyping: Bool
    /// For pictures of an answer.
    static var firstQuestion: String?

    private static let ideas = ["What did I promise this week?", "What did we decide last month?", "Who is waiting for me?", "What is still open with the client?"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.wide) {
                Text("Ask your meetings").headline().accessibilityAddTraits(.isHeader)
                box
                switch stage {
                case .none: if text.isEmpty, earlier.isEmpty { suggestions }
                case .asking:
                    HStack(spacing: Space.medium) {
                        ProgressView().controlSize(.small)
                        Text("Looking through your meetings on this Mac").font(.sized(14))
                        Spacer()
                        Button("Stop") { work?.cancel(); stage = .none }
                    }
                    .card(isUnderstood: true)
                case .answered(let answer): answerCard(answer, to: asked)
                case .listed(let question): list(question)
                case .failed(let why):
                    Label(why, systemImage: "exclamationmark.circle").font(.sized(14)).fixedSize(horizontal: false, vertical: true).card()
                }
                if !earlier.isEmpty {
                    HStack {
                        Text("Before that").sectionTitle()
                        Spacer()
                        Button("Start Over") { clear() }.buttonStyle(.textLink).font(.sized(12))
                    }
                    ForEach(earlier.indices.reversed(), id: \.self) { answerCard(earlier[$0].answer, to: earlier[$0].question).opacity(0.72) }
                }
                if !heard.isEmpty { sounds }
                if !hits.isEmpty, earlier.isEmpty || stage == .none { found }
            }
            .frame(maxWidth: Space.readingWidth, alignment: .leading)
            .padding(Space.huge)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            isTyping = true
            if let question = Self.firstQuestion { text = question; ask() }
        }
        .onChange(of: assistant.askingAbout, initial: true) { _, id in
            guard let id else { return }
            clear()
            only = id
            assistant.askingAbout = nil
        }
        .onChange(of: assistant.wantsAnswerTo, initial: true) { _, question in
            guard let question else { return }
            clear()
            assistant.wantsAnswerTo = nil
            text = question
            ask()
        }
        .task { await engine.refreshSearchIndex() }
        .task(id: text) {
            // A pause in the typing, so that a long library is not searched for every
            // letter of a word.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let found = query.count >= 2 ? await engine.searchTranscripts(query).filter { only == nil || $0.sessionID == only } : []
            guard !Task.isCancelled else { return }
            if found != hits { hits = found }
        }
    }

    private var box: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            HStack(spacing: Space.medium) {
                Image(systemName: "magnifyingglass").font(.sized(17)).foregroundStyle(Palette.quiet).accessibilityHidden(true)
                TextField(isFollowUp ? "Ask a follow-up, or something else" : "Type a word to find it, or ask a question", text: $text).textFieldStyle(.plain).font(.sized(17)).focused($isTyping).onSubmit(ask)
                    // A plain field is as high as its capitals, and cuts off what hangs below the line.
                    .frame(minHeight: TextSize.points(17) * 1.7)
                if !text.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { clear() }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Palette.quiet).frame(width: 28, height: 28).help("Clear")
                }
                Button("Ask", action: ask).buttonStyle(.ink).controlSize(.large).disabled(text.trimmingCharacters(in: .whitespaces).count < 3 || stage == .asking)
            }
            .padding(.leading, Space.large).padding(.trailing, Space.small).padding(.vertical, Space.small)
            .background(Palette.page.opacity(0.78), in: Capsule())
            .overlay { PrismEdge(in: Capsule(), isWorking: stage == .asking) }
            .shadow(color: .black.opacity(0.10), radius: 18, y: 10)
            Picker("In", selection: $only) {
                Text("Every meeting").tag(UUID?.none)
                Divider()
                ForEach(choices) { Text("\($0.title), \($0.createdAt.formatted(.dateTime.day().month()))").tag(UUID?.some($0.id)) }
            }
            .fixedSize().controlSize(.small).padding(.leading, Space.medium)
        }
    }

    private var choices: [Session] {
        let all = engine.sessions.filter { !$0.transcript.isEmpty }
        return all.prefix(20) + all.dropFirst(20).filter { $0.id == only }
    }

    private var isFollowUp: Bool { if case .answered = stage { true } else { false } }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            Text("For example").sectionTitle()
            ForEach(Self.ideas, id: \.self) { idea in
                Button(idea) { text = idea; ask() }.buttonStyle(.textLink).font(.sized(14)).frame(minHeight: 28)
            }
            let summary = engine.searchIndexSummary
            Text(summary.lines > 0 ? "It looks through \(summary.lines.formatted()) lines from \(summary.sessions) meetings, in English, Urdu and Hindi, on this Mac." : "Record a meeting first, and you can ask about it here.").quiet().padding(.top, Space.small)
            if assistant.canFindMeaning, assistant.meaningCount > 0 {
                Text("\(assistant.meaningCount) \(assistant.meaningCount == 1 ? "meeting is" : "meetings are") ready to be searched by meaning, in the words and in the sound.").quiet()
            } else if !assistant.canFindMeaning, assistant.health == .ready, summary.lines > 0 {
                Divider().padding(.vertical, Space.small)
                // Somebody who downloaded it wants it, and so there is nothing to press.
                if meaning.isInstalled { Text("Search by meaning is being set up.").quiet() } else {
                    ModelDownloadRow(title: "To find what was meant", detail: "Finds a moment by its meaning and by its sound, also when it was written down wrong.", fetcher: meaning) { assistant.installMeaning() }
                }
            }
        }
        .card()
        .onAppear {
            meaning.look()
            if meaning.isInstalled, !assistant.canFindMeaning, assistant.health == .ready { assistant.installMeaning() }
        }
    }

    private func answerCard(_ answer: Answer, to question: String) -> some View {
        VStack(alignment: .leading, spacing: Space.large) {
            Text(question).quiet()
            if answer.notFound {
                Text(Answer.notFoundText).font(.sized(17, design: .serif))
                Text(hits.isEmpty ? "Try other words, or the name of the person who said it." : "The closest places are listed below.").quiet()
            }
            ForEach(answer.lines) { line in
                VStack(alignment: .leading, spacing: 6) {
                    Text(line.text).font(.sized(17, design: .serif)).lineSpacing(6).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if let session = assistant.session(line.sessionID) {
                        ProofLine(line.evidence, actions: assistant.actions(for: session))
                        Button("\(line.sessionTitle), \(line.sessionDate.formatted(.dateTime.day().month()))") { engine.revealSession(line.sessionID) }
                            .buttonStyle(.textLink).font(.sized(12)).frame(minHeight: 22).help("Open this meeting")
                    }
                }
            }
            if !answer.notFound {
                HStack {
                    Text("Written on this Mac. Every sentence rests on the words under it.").quiet()
                    Spacer()
                    Button("Copy", systemImage: "doc.on.doc") { Assistant.copy(answer.lines.map { "\($0.text) (\($0.sessionTitle), \($0.sessionDate.formatted(date: .abbreviated, time: .omitted)))" }.joined(separator: "\n")) }
                        .buttonStyle(.textLink).font(.sized(12)).help("Copy this answer, with the meetings it comes from")
                }
            }
            if assistant.canFindMeaning, heard.isEmpty, question == asked {
                HStack(spacing: Space.small) {
                    Text("Not in the words?").quiet()
                    Button(isListening ? "Listening…" : "Listen for It", systemImage: "ear") { listen(question) }.buttonStyle(.textLink).font(.sized(13, weight: .medium)).disabled(isListening || engine.state.isActive)
                        .help("Searches the sound of your meetings by meaning. It finds what was written down wrong.")
                }
            }
        }
        .card(isUnderstood: true, padding: Space.wide)
    }

    // MARK: What is already known

    /// All of it, and as it is now: what is ticked off here is ticked off everywhere.
    @ViewBuilder private func list(_ question: StandingQuestion) -> some View {
        let meetings = assistant.readMeetings.filter { only == nil || $0.id == only }
        Text(asked).quiet().padding(.leading, Space.medium)
        switch question.about {
        case .mine, .theirs:
            let found = question.promises(among: assistant.promises).filter { promise in only == nil || promise.proofs.contains { $0.sessionID == only } }
            if found.isEmpty { nothing(question) } else { PromiseGroup(title: title(question), symbol: "checklist", promises: found) }
        case .decisions, .open, .risks:
            let found = question.findings(among: meetings)
            if found.isEmpty { nothing(question) } else {
                ForEach(found, id: \.meeting.id) { one in
                    VStack(alignment: .leading, spacing: Space.medium) {
                        Button("\(one.meeting.title), \(one.meeting.date.formatted(.dateTime.day().month()))") { engine.revealSession(one.meeting.id) }.buttonStyle(.textLink).font(.sized(13, weight: .medium)).help("Open this meeting")
                        ForEach(one.insights) { insight in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(insight.text).font(.sized(15)).lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                if let proof = insight.evidence.first, let session = assistant.session(one.meeting.id) { ProofLine(proof, actions: assistant.actions(for: session)) }
                            }
                        }
                    }
                    .card(isUnderstood: true, padding: Space.wide)
                }
            }
        }
        let unread = engine.sessions.count { !$0.transcript.isEmpty && assistant.insights[$0.id] == nil && $0.isSample != true }
        HStack(spacing: Space.small) {
            Text("From the \(meetings.count) \(meetings.count == 1 ? "meeting" : "meetings") Scribe has read\(unread > 0 && only == nil ? ". \(unread) more \(unread == 1 ? "is" : "are") not read yet" : "").").quiet()
            Button("Search the Words Instead") { answer(asked) }.buttonStyle(.textLink).font(.sized(12))
        }
        .padding(.leading, Space.medium)
    }

    private func title(_ question: StandingQuestion) -> String {
        if question.isAboutDue { return question.about == .mine ? "To be done by you" : "To be done by \(question.people.first ?? "others")" }
        return question.about == .mine ? "Promised by you" : "Promised by \(question.people.first ?? "others")"
    }

    private func nothing(_ question: StandingQuestion) -> some View {
        let what = switch question.about {
        case .mine: question.isAboutDue ? "Nothing is due from you then." : "You promised nothing then that Scribe knows of."
        case .theirs: "\(question.people.first ?? "Nobody else") promised nothing then that Scribe knows of."
        case .decisions: "Nothing was decided then that Scribe knows of."
        case .open: "No question is open."
        case .risks: "Nobody spoke of a risk."
        }
        return Text(what).font(.sized(17, design: .serif)).card(isUnderstood: true, padding: Space.wide)
    }

    /// What Scribe heard, not what it wrote: to be listened to, and proof of nothing.
    private var sounds: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("Sounds like it", systemImage: "ear").sectionTitle()
            Text("Found in the sound itself. The words written down for these may be wrong, so listen.").quiet().padding(.bottom, 6)
            ForEach(Array(heard.enumerated()), id: \.offset) { index, place in
                if let session = assistant.session(place.sessionID) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
                        Button(formatDuration(place.start), systemImage: "play.fill") { assistant.player.play(max(0, place.start - 1)...min(session.duration, place.end + 1), of: session, in: engine.store, isRecording: engine.state.isActive) }
                            .controlSize(.small).monospacedDigit().disabled(engine.state.isActive).help("Hear this")
                        VStack(alignment: .leading, spacing: 3) {
                            Button("\(session.title), \(session.createdAt.formatted(.dateTime.day().month()))") { engine.revealSession(session.id) }.buttonStyle(.textLink).font(.sized(13, weight: .medium)).lineLimit(1)
                            let words = session.transcript.filter { $0.startMediaTime >= place.start - 0.1 && $0.startMediaTime < place.end }.map(\.text).joined(separator: " ")
                            if !words.isEmpty { ScriptText(words, size: TextSize.points(12)).foregroundStyle(Palette.quiet).lineLimit(2) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8)
                    if index < heard.count - 1 { Divider().opacity(0.6) }
                }
            }
        }
        .card(isUnderstood: true)
    }

    private func listen(_ question: String) {
        isListening = true
        let only = only
        Task {
            heard = await assistant.listenFor(question, only: only)
            isListening = false
        }
    }

    private var found: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(hits.count == 200 ? "First 200 places" : hits.count == 1 ? "1 place" : "\(hits.count) places", systemImage: "text.magnifyingglass").sectionTitle().padding(.bottom, 6)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(hits) { hit in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: Space.small) {
                            Button(hit.sessionTitle) { engine.revealSession(hit.sessionID) }.buttonStyle(.textLink).font(.sized(13, weight: .medium)).lineLimit(1)
                            Text(hit.sessionDate.formatted(.dateTime.day().month())).quiet()
                            if hit.kind == .screen { Label("On screen", systemImage: "text.viewfinder").quiet() }
                            if hit.isBySound { Text("Sounds the same").quiet() }
                        }
                        ScriptText(hit.context, size: TextSize.points(13)).lineLimit(3)
                        if let session = assistant.session(hit.sessionID), hit.kind == .speech {
                            Button(formatDuration(hit.mediaTime), systemImage: "play.fill") {
                                assistant.player.play(from: max(0, hit.mediaTime - 2), of: session, in: engine.store, isRecording: engine.state.isActive)
                            }
                            .controlSize(.small).monospacedDigit().disabled(engine.state.isActive).help("Hear this")
                        }
                    }
                    .padding(.vertical, 10)
                    if hit.id != hits.last?.id { Divider().opacity(0.6) }
                }
            }
        }
        .card()
    }

    private func clear() {
        work?.cancel()
        text = ""
        stage = .none
        heard = []
        earlier = []
        isTyping = true
    }

    private func ask() {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard question.count >= 3 else { return }
        work?.cancel()
        if case .answered(let answer) = stage { earlier = Array((earlier + [(asked, answer)]).suffix(3)) }
        asked = question
        heard = []
        // Ready for the next one.
        text = ""
        if !assistant.insights.isEmpty, let known = StandingQuestion.read(question, people: assistant.everybody) { stage = .listed(known); return }
        answer(question)
    }

    private func answer(_ question: String) {
        stage = .asking
        let only = only, before = earlier.map(\.question)
        work = Task {
            do {
                let answer = try await assistant.ask(question, only: only, earlier: before)
                if !Task.isCancelled { stage = .answered(answer) }
            } catch {
                if !Task.isCancelled { stage = .failed((error as? MindError)?.explanation ?? "The question could not be answered: \(error.localizedDescription)") }
            }
        }
    }
}
