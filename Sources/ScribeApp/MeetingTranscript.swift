import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// What was said, set like something to read.
///
/// Lines by one person run together under their name, so that a page is a
/// conversation and not a log. A click on any line plays it.
@MainActor
struct MeetingTranscript: View {
    enum Writing: String, CaseIterable { case original = "As Spoken", roman = "Roman Letters", english = "English" }

    var session: Session
    @Binding var target: TimeInterval?
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @State private var writing = Writing.original
    @State private var correcting: TranscriptSegment?
    @State private var corrected = ""
    @State private var find = ""
    @State private var known = Remembered<Session, [TranscriptBlock]>()

    var body: some View {
        let blocks = known(session) { TranscriptBlock.make($0) }
        if blocks.isEmpty {
            ContentUnavailableView("No Transcript", systemImage: "text.badge.xmark", description: Text("Choose More, then Write It Down, to make one from the sound."))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.wide) {
                        ForEach(blocks) { block in view(block).id(block.id) }
                    }
                    .padding(Space.wide)
                    .frame(maxWidth: Space.readingWidth, alignment: .leading)
                    .background(Palette.page, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .padding(.horizontal, Space.wide).padding(.top, 52).padding(.bottom, Space.huge)
                    .frame(maxWidth: .infinity)
                }
                .overlay(alignment: .top) { controls(blocks, proxy) }
                .onAppear { jump(proxy, blocks) }
                .onChange(of: target) { jump(proxy, blocks) }
            }
            .task(id: writing) { if writing == .english { await assistant.translate(session) } }
            .alert("What was really said?", isPresented: Binding(get: { correcting != nil }, set: { if !$0 { correcting = nil } }), presenting: correcting) { line in
                TextField("Words", text: $corrected)
                Button("Save") { assistant.correct(line.id, to: corrected, in: session.id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Your words are kept even if this meeting is written down again.") }
        }
    }

    /// Floats over the page, so it is glass.
    private func controls(_ blocks: [TranscriptBlock], _ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: Space.medium) {
            Picker("Letters", selection: $writing) { ForEach(Writing.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize()
                .help("Read it as it was spoken, in Roman letters, or in English")
            if writing == .english, let progress = assistant.translating[session.id] {
                ProgressView(value: progress).frame(width: 60).controlSize(.small)
            }
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.quiet).accessibilityHidden(true)
                TextField("Find in this meeting", text: $find).textFieldStyle(.plain).frame(minWidth: 60, idealWidth: 150, maxWidth: 150)
                    .onSubmit { next(blocks, proxy) }
            }
            .font(.sized(13))
        }
        .padding(.horizontal, Space.medium).padding(.vertical, 6).floatingGlass().padding(.top, Space.small)
        // The player takes this place while something is playing.
        .opacity(assistant.player.playing?.session == session.id ? 0 : 1)
        .allowsHitTesting(assistant.player.playing?.session != session.id)
    }

    private func next(_ blocks: [TranscriptBlock], _ proxy: ScrollViewProxy) {
        let hits = blocks.filter { $0.lines.contains { matches($0.text) } }
        guard let hit = hits.first(where: { $0.start > (lastFound ?? -1) }) ?? hits.first else { return }
        lastFound = hit.start
        proxy.scrollTo(hit.id, anchor: .top)
    }

    @State private var lastFound: TimeInterval?

    private func matches(_ text: String) -> Bool { !find.isEmpty && text.localizedStandardContains(find) }

    private func jump(_ proxy: ScrollViewProxy, _ blocks: [TranscriptBlock]) {
        guard let time = target, let block = blocks.last(where: { $0.start <= time + 0.5 }) ?? blocks.first else { return }
        proxy.scrollTo(block.id, anchor: .top)
        target = nil
    }

    private func view(_ block: TranscriptBlock) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Space.small) {
                if block.screen != nil { Image(systemName: "text.viewfinder").foregroundStyle(Palette.quiet) } else {
                    if let person = block.person { PersonMark(person, size: 9) } else { Circle().fill(Palette.silver).frame(width: 8, height: 8) }
                }
                if !block.speaker.isEmpty { Text(block.speaker).font(.sized(12, weight: .semibold)) }
                Text(formatDuration(block.start)).font(.sized(12)).monospacedDigit().foregroundStyle(Palette.quiet)
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            if let entry = block.screen {
                Text(entry.text).font(.sized(12)).foregroundStyle(Palette.quiet).lineLimit(8).textSelection(.enabled)
                    .padding(Space.medium).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.line.opacity(0.04), in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
            }
            ForEach(block.lines) { line in lineView(line) }
        }
    }

    private func lineView(_ line: TranscriptSegment) -> some View {
        let isHeard = assistant.player.playing?.session == session.id && line.startMediaTime <= assistant.player.position && assistant.player.position < line.endMediaTime
        return VStack(alignment: .leading, spacing: 2) {
            ScriptText(text(line), size: TextSize.points(14), isUnclear: line.certainty == .unclear && writing == .original)
            if line.certainty == .unclear {
                Text("Not clear").font(.sized(11)).foregroundStyle(Palette.attention)
            }
        }
        .frame(maxWidth: .infinity, alignment: TextScript.classify(text(line)).isRightToLeft ? .trailing : .leading)
        .padding(.horizontal, Space.small).padding(.vertical, 3)
        .background(isHeard ? Palette.ink.opacity(0.16) : matches(line.text) ? Palette.ink.opacity(0.28) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, -Space.small)
        .contentShape(Rectangle())
        .onTapGesture { play(line) }
        .contextMenu {
            Button("Play From Here", systemImage: "play") { play(line) }
            Button("Copy", systemImage: "doc.on.doc") { Assistant.copy(text(line)) }
            Divider()
            Button("Correct This Line…", systemImage: "pencil") { corrected = line.text; correcting = line }
        }
        .help("Click to hear this")
        .accessibilityAction(named: "Play from here") { play(line) }
    }

    private func play(_ line: TranscriptSegment) {
        assistant.player.play(from: max(0, line.startMediaTime - 0.3), of: session, in: engine.store, isRecording: engine.state.isActive)
    }

    private func text(_ line: TranscriptSegment) -> String {
        let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch writing {
        case .original: return text
        case .roman: return TextScript.classify(text) == .latin ? text : line.romanizedText ?? text.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? text
        case .english: return assistant.english[session.id]?[line.id] ?? text
        }
    }
}
