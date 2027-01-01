import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeMind
import ScribeUI
import SwiftUI

/// One box. Typing finds the words; Return answers the question.
@MainActor
struct AskPane: View {
    enum Stage: Equatable { case none, asking, answered(Answer), failed(String) }

    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var text = ""
    @State private var asked = ""
    @State private var hits: [TranscriptSearchHit] = []
    @State private var stage = Stage.none
    @State private var work: Task<Void, Never>?
    @State private var only: UUID?
    @FocusState private var isTyping: Bool

    private static let ideas = ["What did I promise this week?", "What did we decide about the budget?", "Who is waiting for me?", "What is still open with the client?"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.wide) {
                Text("Ask your meetings").headline().accessibilityAddTraits(.isHeader)
                box
                switch stage {
                case .none: if text.isEmpty { suggestions }
                case .asking:
                    HStack(spacing: Space.medium) {
                        ProgressView().controlSize(.small)
                        Text("Looking through your meetings on this Mac").font(.system(size: 14))
                        Spacer()
                        Button("Stop") { work?.cancel(); stage = .none }
                    }
                    .card(isUnderstood: true)
                case .answered(let answer): answerCard(answer)
                case .failed(let why):
                    Label(why, systemImage: "exclamationmark.circle").font(.system(size: 14)).fixedSize(horizontal: false, vertical: true).card()
                }
                if !hits.isEmpty { found }
            }
            .frame(maxWidth: Space.readingWidth, alignment: .leading)
            .padding(Space.huge)
            .frame(maxWidth: .infinity)
        }
        .onAppear { isTyping = true }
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
                Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundStyle(Palette.quiet).accessibilityHidden(true)
                TextField("Type a word to find it, or ask a question", text: $text).textFieldStyle(.plain).font(.system(size: 17)).focused($isTyping).onSubmit(ask)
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
                ForEach(engine.sessions.filter { !$0.transcript.isEmpty }.prefix(20)) { Text($0.title).tag(UUID?.some($0.id)) }
            }
            .fixedSize().controlSize(.small).padding(.leading, Space.medium)
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            Text("For example").sectionTitle()
            ForEach(Self.ideas, id: \.self) { idea in
                Button(idea) { text = idea; ask() }.buttonStyle(.textLink).font(.system(size: 14)).frame(minHeight: 28)
            }
            let summary = engine.searchIndexSummary
            Text(summary.lines > 0 ? "It looks through \(summary.lines.formatted()) lines from \(summary.sessions) meetings, in English, Urdu and Hindi, on this Mac." : "Record a meeting first, and you can ask about it here.").quiet().padding(.top, Space.small)
        }
        .card()
    }

    private func answerCard(_ answer: Answer) -> some View {
        VStack(alignment: .leading, spacing: Space.large) {
            Text(asked).quiet()
            if answer.notFound {
                Text(Answer.notFoundText).font(.system(size: 17, design: .serif))
                Text(hits.isEmpty ? "Try other words, or the name of the person who said it." : "The closest places are listed below.").quiet()
            }
            ForEach(answer.lines) { line in
                VStack(alignment: .leading, spacing: 6) {
                    Text(line.text).font(.system(size: 17, design: .serif)).lineSpacing(6).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if let session = assistant.session(line.sessionID) {
                        ProofLine(line.evidence, actions: assistant.actions(for: session))
                        Button("\(line.sessionTitle), \(line.sessionDate.formatted(.dateTime.day().month()))") { engine.revealSession(line.sessionID) }
                            .buttonStyle(.textLink).font(.system(size: 12)).frame(minHeight: 22).help("Open this meeting")
                    }
                }
            }
            if !answer.notFound { Text("Written on this Mac. Every sentence rests on the words under it.").quiet() }
        }
        .card(isUnderstood: true, padding: Space.wide)
    }

    private var found: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(hits.count == 200 ? "First 200 places" : hits.count == 1 ? "1 place" : "\(hits.count) places", systemImage: "text.magnifyingglass").sectionTitle().padding(.bottom, 6)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(hits) { hit in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: Space.small) {
                            Button(hit.sessionTitle) { engine.revealSession(hit.sessionID) }.buttonStyle(.textLink).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text(hit.sessionDate.formatted(.dateTime.day().month())).quiet()
                            if hit.kind == .screen { Label("On screen", systemImage: "text.viewfinder").quiet() }
                            if hit.isBySound { Text("Sounds the same").quiet() }
                        }
                        ScriptText(hit.context, size: 13).lineLimit(3)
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
        isTyping = true
    }

    private func ask() {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard question.count >= 3 else { return }
        work?.cancel()
        asked = question
        stage = .asking
        let only = only
        work = Task {
            do {
                let answer = try await assistant.ask(question, only: only)
                if !Task.isCancelled { stage = .answered(answer) }
            } catch {
                if !Task.isCancelled { stage = .failed((error as? MindError)?.explanation ?? "The question could not be answered: \(error.localizedDescription)") }
            }
        }
    }
}
