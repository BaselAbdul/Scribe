import ScribeAudio
import ScribeCore
import ScribeInsight
import ScribeUI
import SwiftUI

/// One meeting on the phone: what came of it, what was said, and the recording itself.
struct MeetingScreen: View {
    enum Side: String, CaseIterable { case summary = "Summary", transcript = "Transcript", details = "Details" }

    var session: Session
    @Environment(RecordingEngine.self) private var engine
    @Environment(PhoneLibrary.self) private var library
    @Environment(MacLink.self) private var mac
    @State private var side: Side
    @State private var target: UUID?

    init(session: Session) {
        self.session = session
        #if DEBUG
        _side = State(initialValue: UserDefaults.standard.string(forKey: "ScribeSide").flatMap(Side.init) ?? .summary)
        #else
        _side = State(initialValue: .summary)
        #endif
    }

    private var insights: MeetingInsights? { library.insights[session.id] }
    @State private var notes: [Note] = []

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $side) { ForEach(Side.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).padding(.horizontal, Space.card).padding(.vertical, Space.small)
            switch side {
            case .summary: summary
            case .transcript: transcript
            case .details: RecordingDetails(session: session, player: library.player)
            }
        }
        .background { Wash() }
        .safeAreaInset(edge: .bottom) { PlayerCapsule(session: session) }
        // The summary has the name as its headline.
        .navigationTitle(side == .summary ? "" : session.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let url = engine.store.playbackURL(for: session) {
                    let isPlaying = library.player.playingID == session.id && !library.player.isPaused
                    Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill") { library.player.toggle(url: url, id: session.id) }.disabled(engine.state != .idle)
                }
                ShareMenu(session: session, insights: insights)
            }
        }
        .task(id: insights?.notes?.count) { notes = NoteBook.load(from: engine.store.directory(for: session.id)).notes }
        .onDisappear { if library.player.playingID == session.id { library.player.stop() } }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(session.title).font(.system(.title, design: .serif, weight: .semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Text("\(session.createdAt.formatted(date: .complete, time: .shortened)), \(spokenLength(session.duration))").font(.subheadline).foregroundStyle(Palette.quiet)
        }
    }

    private var summary: some View {
        let model = MeetingPageModel.make(session: session, insights: insights, stage: nil)
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.large) {
                heading
                if let undo = library.undo {
                    HStack { Text(undo.label); Spacer(); Button("Undo") { undo.action() }; Button("Dismiss") { library.dismissUndo() } }.font(.subheadline).card(padding: Space.medium)
                }
                if insights == nil { waiting; notesCard } else {
                    if case .unproven = model.stage { Label(model.stage.sentence, systemImage: "questionmark.circle").frame(maxWidth: .infinity, alignment: .leading).card() }
                    if !model.brief.isEmpty { BriefCard(lines: model.brief, note: "Written by your Mac from \(insights?.insights.count ?? 0) findings, each checked against what was said. Play the line before you rely on it.", coverage: model.coverage) }
                    notesCard
                    if model.outline.count > 1 { OutlineCard(model.outline) }
                    ForEach(model.sections) { InsightSection($0, actions: library.actions(for: session)) }
                    ForEach(model.folds) { FoldedSection($0, actions: library.actions(for: session)) }
                    if model.outline.isEmpty, !model.alsoDiscussed.isEmpty {
                        VStack(alignment: .leading, spacing: Space.small) {
                            Label("Also discussed", systemImage: "text.bubble").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.quiet)
                            ForEach(model.alsoDiscussed, id: \.self) { Text($0) }
                        }
                        .card()
                    }
                }
            }
            .frame(maxWidth: Space.readingWidth, alignment: .leading)
            .padding(.horizontal, Space.card).padding(.vertical, Space.medium)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var notesCard: some View {
        if !notes.isEmpty { NotesCard(notes: notes, filled: insights?.notes, actions: library.actions(for: session)) }
    }

    @ViewBuilder private var waiting: some View {
        if mac.mac == nil { MacStatusCard() } else if mac.wasDeletedOnMac(session.id) {
            VStack(alignment: .leading, spacing: Space.medium) {
                Label("Deleted on your Mac", systemImage: "macbook.slash").font(.body.weight(.medium))
                Text("It is still on this iPhone. Send it again if you want your Mac to read it.").font(.subheadline).foregroundStyle(Palette.quiet)
                Button("Send Again") { mac.sendAgain(session.id) }.buttonStyle(.ink).disabled(mac.isWorking)
            }
            .card()
        } else {
            VStack(alignment: .leading, spacing: Space.medium) {
                Label(mac.isOnMac(session.id) ? "Your Mac has this and is working on it" : "Not on your Mac yet", systemImage: "macbook.and.iphone").font(.body.weight(.medium))
                Text(mac.isOnMac(session.id) ? "What was decided and promised comes back here the next time both are on the same Wi-Fi." : "It is sent by itself when both are on the same Wi-Fi and Scribe is open.").font(.subheadline).foregroundStyle(Palette.quiet)
                Button(mac.isOnMac(session.id) ? "Check Now" : "Send Now") { mac.sync(isAsked: true) }.buttonStyle(.ink).disabled(mac.isWorking)
                if case .failed(let why) = mac.status { Text(why).font(.footnote).foregroundStyle(Palette.attention) }
            }
            // Colour only while the model on the Mac is at work on it.
            .card(isUnderstood: mac.isOnMac(session.id))
        }
    }

    private var transcript: some View {
        let blocks = TranscriptBlock.make(session)
        return ScrollView {
            if blocks.isEmpty {
                ContentUnavailableView("Nothing Written Down Yet", systemImage: "text.badge.xmark", description: Text("Your Mac does this when it has the recording. To do it on this iPhone, choose Details, then Write It Down."))
            } else {
                LazyVStack(alignment: .leading, spacing: Space.wide) {
                    ForEach(blocks) { block in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: Space.small) {
                                if block.screen != nil { Image(systemName: "text.viewfinder") } else { if let person = block.person { PersonMark(person, size: 10) } else { Circle().fill(Palette.silver).frame(width: 9, height: 9) } }
                                if !block.speaker.isEmpty { Text(block.speaker).font(.subheadline.weight(.semibold)) }
                                Text(formatDuration(block.start)).font(.subheadline).monospacedDigit().foregroundStyle(Palette.quiet)
                            }
                            .accessibilityElement(children: .combine)
                            if let entry = block.screen { Text(entry.text).font(.footnote).foregroundStyle(Palette.quiet).lineLimit(8) }
                            ForEach(block.lines) { line in
                                Button { play(line) } label: {
                                    ScriptText(line.text.trimmingCharacters(in: .whitespacesAndNewlines), size: 17, isUnclear: line.certainty == .unclear)
                                        .frame(maxWidth: .infinity, alignment: TextScript.classify(line.text).isRightToLeft ? .trailing : .leading)
                                        .padding(.vertical, 3).padding(.horizontal, 6)
                                        .background(isHeard(line) ? Palette.ink.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                        .contentShape(Rectangle())
                                }
                                // The mark of what is playing reaches out a little. The words stay in line with the name.
                                .padding(.horizontal, -6)
                                .buttonStyle(.plain).accessibilityHint("Plays from here")
                            }
                        }
                    }
                }
                .card()
                .padding(.horizontal, Space.large).padding(.vertical, Space.medium)
            }
        }
    }

    private func isHeard(_ line: TranscriptSegment) -> Bool {
        library.player.playingID == session.id && line.startMediaTime <= library.player.position && library.player.position < line.endMediaTime
    }

    private func play(_ line: TranscriptSegment) {
        guard engine.state == .idle, let url = engine.store.playbackURL(for: session) else { return }
        library.player.play(url: url, id: session.id, from: max(0, line.startMediaTime - 0.3))
    }
}

/// Everything that can be sent from a meeting, in one place.
struct ShareMenu: View {
    var session: Session
    var insights: MeetingInsights?
    @Environment(RecordingEngine.self) private var engine
    @Environment(HandoffPresenter.self) private var handoff

    private var summary: String? {
        guard let insights else { return nil }
        let model = MeetingPageModel.make(session: session, insights: insights, stage: nil)
        var lines = [session.title, session.createdAt.formatted(date: .long, time: .shortened), ""] + model.brief.map(\.text)
        for section in model.sections { lines += ["", section.title] + section.rows.map { row in "- " + row.insight.text + (row.owner.map { " (\($0))" } ?? "") } }
        return lines.joined(separator: "\n")
    }

    private var words: String {
        TranscriptBlock.make(session).filter { $0.screen == nil }.map { block in (block.speaker.isEmpty ? "" : block.speaker + ": ") + block.lines.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ") }.joined(separator: "\n\n")
    }

    var body: some View {
        Menu("Share", systemImage: "square.and.arrow.up") {
            if let summary { ShareLink(item: summary) { Label("Summary", systemImage: "sparkles") } }
            if !session.transcript.isEmpty { ShareLink(item: words) { Label("What Was Said", systemImage: "text.alignleft") } }
            if let url = engine.store.playbackURL(for: session) { ShareLink(item: url) { Label("Sound", systemImage: "waveform") } }
            if handoff.isAvailable, !session.transcript.isEmpty {
                Section("Ask Claude or ChatGPT") {
                    ForEach(HandoffPresenter.offeredKinds(hasScreenText: HandoffPresenter.hasScreenText(session)).prefix(4), id: \.self) { kind in
                        Button(kind.title, systemImage: kind.symbolName) { handoff.begin(HandoffPrompt(kind), for: session) }
                    }
                    Button("Something Else\u{2026}", systemImage: "square.and.pencil") { handoff.beginCustom(for: session) }
                }
            }
        }
    }
}

/// What is playing, over what is being read.
struct PlayerCapsule: View {
    var session: Session
    @Environment(PhoneLibrary.self) private var library
    @State private var drag: TimeInterval?

    var body: some View {
        let player = library.player
        if player.playingID == session.id {
            HStack(spacing: Space.medium) {
                Button(player.isPaused ? "Play" : "Pause", systemImage: player.isPaused ? "play.fill" : "pause.fill") { player.togglePause() }.labelStyle(.iconOnly).font(.title3).frame(width: 44, height: 44)
                Text(formatDuration(drag ?? player.position)).font(.subheadline).monospacedDigit()
                Slider(value: Binding(get: { drag ?? player.position }, set: { drag = $0 }), in: 0...max(1, player.duration)) { if !$0, let time = drag { player.seek(to: time); drag = nil } }.accessibilityLabel("Position")
                Button("Stop", systemImage: "xmark") { player.stop() }.labelStyle(.iconOnly).frame(width: 44, height: 44)
            }
            .padding(.horizontal, Space.small).floatingGlass().padding(.horizontal, Space.card).padding(.bottom, Space.small)
        }
    }
}
