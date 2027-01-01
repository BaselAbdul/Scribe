import AVFoundation
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI
import UniformTypeIdentifiers

/// Saved recordings: play, rename, transcribe, share, delete.
struct RecordingsTab: View {

    @Environment(RecordingEngine.self) private var engine
    @Environment(PhoneLibrary.self) private var library
    /// A meeting asked for from another tab.
    @Binding var open: UUID?
    private var player: SessionPlayer { library.player }
    @State private var renaming: Session?
    @State private var draftTitle = ""
    /// Session IDs rather than sessions, so an open detail screen redraws when
    /// its session changes underneath it -- a rename, or a transcription pass
    /// finishing. Pushing the value itself would pin a snapshot taken at the
    /// moment of the tap.
    @State private var path: [UUID] = []
    /// Selection mode, driven explicitly rather than through `EditButton` so
    /// that leaving it can also clear the selection — an Edit button that
    /// remembers ticks from the last visit invites a confirmation dialog about
    /// recordings the user has forgotten they chose.
    @State private var editMode: EditMode = .inactive
    @State private var selection = Set<UUID>()
    @State private var isConfirmingBulkDelete = false
    @State private var query = ""
    @State private var hits: [TranscriptSearchHit] = []
    @State private var searched: String?
    /// The system document picker, and the sheet that runs the import the
    /// picker's result feeds. Two separate presentations on purpose: the
    /// picker is the system's and cannot host progress, and an import of a
    /// 30 MB meeting over iCloud needs somewhere to report itself for minutes
    /// after the picker has gone.
    @State private var isPickingImport = false
    @State private var importModel: SessionImportModel?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if isSearching {
                    searchResults
                } else if engine.sessions.isEmpty {
                    // The empty state is where the Import button matters most.
                    // A phone that has never recorded anything is exactly the
                    // phone whose owner wants the Mac's meetings on it, and
                    // the toolbar button is easy to miss over a blank screen.
                    ContentUnavailableView {
                        Label("No recordings yet", systemImage: "waveform")
                    } description: {
                        Text("Recordings you make appear here. You can also import one "
                             + "from the Mac, out of iCloud Drive → Documents → Scribe.")
                    } actions: {
                        Button("Import from Files") { isPickingImport = true }
                            .buttonStyle(.ink)
                    }
                } else {
                    List(selection: selectionBinding) {
                        ForEach(engine.sessions) { session in
                            NavigationLink(value: session.id) {
                                row(for: session)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    engine.deleteSession(session.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    renaming = session
                                    draftTitle = session.title
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                            }
                            .swipeActions(edge: .leading) {
                                if let url = engine.store.playbackURL(for: session) {
                                    Button {
                                        player.toggle(url: url, id: session.id)
                                    } label: {
                                        Label("Play", systemImage: "play.fill")
                                    }
                                }
                            }
                        }
                        .listRowBackground(Palette.page.opacity(0.70))
                    }
                }
            }
            .scrollContentBackground(.hidden).background { Wash() }
            .navigationTitle("Meetings")
            .onChange(of: open, initial: true) { _, id in if let id { path = [id]; open = nil } }
            .searchable(text: $query, prompt: "Search transcripts")
            .environment(\.editMode, editModeBinding)
            .toolbar { selectionToolbar }
            // Standard iOS behaviour for a selection session, and here it is also
            // the fix for a real collision. On iOS 26 the tab bar is the floating
            // style: it sits *above* content rather than partitioning it, so a
            // `.bottomBar` toolbar renders underneath it and Delete cannot be
            // tapped at all. Hiding the bar for the duration of the selection
            // gives the toolbar the space, which is cheaper and less fragile than
            // insetting around something designed to float — and leaving the tab
            // bar up during a selection would be wrong anyway, since switching
            // tabs mid-selection has no meaning.
            .toolbar(editMode.isEditing ? .hidden : .visible, for: .tabBar)
            .navigationDestination(for: UUID.self) { id in
                if let session = engine.sessions.first(where: { $0.id == id }) {
                    MeetingScreen(session: session)
                }
            }
            // Named, and the count is in the button rather than only the title,
            // because this is the one action here that cannot be undone. The
            // titles are listed when there are few enough to read: "Delete 3
            // Recordings" is a number, whereas seeing the name of a real meeting
            // in the list is what stops the tap.
            .confirmationDialog(deleteConfirmationTitle,
                                isPresented: $isConfirmingBulkDelete,
                                titleVisibility: .visible) {
                Button("Delete \(selection.count) Recording\(selection.count == 1 ? "" : "s")",
                       role: .destructive) {
                    performBulkDelete()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(deleteConfirmationMessage)
            }
            .refreshable { engine.reloadSessions() }
            // Folders *and* session.json, because which of the two is easy to
            // tap depends on where the user starts. Navigating into a session
            // folder in Files and pressing Open picks the folder; tapping the
            // recording's own file from a search or a recent item picks the
            // JSON. Both name the same recording, so both are accepted rather
            // than one of them being a dead end with a correction attached.
            .fileImporter(isPresented: $isPickingImport,
                          allowedContentTypes: [.folder, .json],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let model = SessionImportModel(store: engine.store)
                    importModel = model
                    model.begin(url)
                case .failure:
                    // The picker's own failures are cancellation and nothing
                    // else worth a dialog; it has already told the user.
                    break
                }
            }
            .sheet(item: $importModel) { model in
                SessionImportSheet(model: model) { imported in
                    // Straight to the transcript, which is what the import
                    // was for. Landing back on a list and having to find the
                    // new row would be the wrong end of the journey.
                    path = [imported.id]
                }
                .environment(engine)
            }
            .onAppear {
                engine.reloadSessions()
                #if DEBUG
                // Puts a query in the search field, the same way the flags
                // below open a recording. Results depend on sessions having
                // loaded, so it waits like they do.
                //
                //   xcrun simctl launch <udid> com.scribe.mobile \
                //     -ScribeInitialTab recordings -ScribeSearchQuery deadline
                if let seeded = UserDefaults.standard.string(forKey: "ScribeSearchQuery") {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1200))
                        query = seeded
                    }
                }
                // Same debug launch mechanism as RootView's initial tab, for
                // the same reason: it is the only way to get a screenshot of
                // this screen without a UI test target.
                //
                //   xcrun simctl launch <udid> com.scribe.mobile \
                //     -ScribeInitialTab recordings -ScribeOpenFirstRecording YES
                // Deferred for the same reason as the block below: `sessions` is
                // still empty at `onAppear`, so this silently opened nothing and
                // photographed the list instead of the detail screen.
                if path.isEmpty,
                   UserDefaults.standard.bool(forKey: "ScribeOpenFirstRecording") {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(800))
                        guard path.isEmpty, let first = engine.sessions.first else { return }
                        path = [first.id]
                    }
                }
                // Opens straight into selection mode with everything ticked:
                //
                //   xcrun simctl launch <udid> com.scribe.mobile \
                //     -ScribeInitialTab recordings -ScribeSelectRecordings YES
                //
                // The only way to photograph this screen's edit state without a
                // UI test target, which is what -ScribeOpenFirstRecording above
                // exists for too. Added to prove the Delete button clears the
                // floating tab bar rather than asserting that it does.
                if UserDefaults.standard.bool(forKey: "ScribeSelectRecordings") {
                    // Deferred, because `reloadSessions()` above populates the
                    // list asynchronously and it is still empty at this point —
                    // the first attempt at this selected nothing and photographed
                    // a screen that was not in edit mode.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(800))
                        guard !engine.sessions.isEmpty else { return }
                        editMode = .active
                        selection = Set(engine.sessions.map(\.id))
                    }
                }
                #endif
            }
            .alert("Rename recording", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } })) {
                    TextField("Title", text: $draftTitle)
                    Button("Cancel", role: .cancel) { renaming = nil }
                    Button("Save") {
                        if let session = renaming {
                            let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty { engine.renameSession(session.id, to: trimmed) }
                        }
                        renaming = nil
                    }
                }
        }
    }

    // MARK: Selection, and why it is handed over conditionally

    /// The selection binding, and the edit-mode binding below it, exist *only*
    /// while a selection session is actually running.
    ///
    /// Both were unconditional when multi-select was added, and that silently
    /// broke the one thing this screen is for. A `List` holding a selection
    /// binding, with an `editMode` binding visible in its environment, routes a
    /// row tap to selection rather than to the row's `NavigationLink` — even
    /// when edit mode is `.inactive` and nothing on screen suggests a selection
    /// is in progress. Tapping a recording did nothing at all: no navigation, no
    /// highlight, no error. The list looked completely normal, Edit and Done and
    /// delete all behaved, and the compiler had nothing to say.
    ///
    /// Handing over `nil` outside a selection session makes this a plain `List`
    /// again, which is exactly what it was before multi-select existed and what
    /// navigation needs. The Edit button reads the `@State` directly, not the
    /// environment, so it still turns the session on from a standing start.
    private var selectionBinding: Binding<Set<UUID>>? {
        editMode.isEditing ? $selection : nil
    }

    private var editModeBinding: Binding<EditMode>? {
        editMode.isEditing ? $editMode : nil
    }

    // MARK: Search

    /// Two characters, not one. A single letter matches most of the corpus and
    /// the result is a list nobody reads, built on every keystroke.
    private var isSearching: Bool {
        query.trimmingCharacters(in: .whitespaces).count >= 2
    }

    /// Full-text over transcripts, not a filter on titles.
    ///
    /// The index behind this holds transcript text only and lives outside the
    /// recordings folder. That is the hard constraint on the Mac, where the
    /// audio is evicted to iCloud and a search that walked the session folders
    /// would pull gigabytes back the first time anyone typed a word. The phone
    /// keeps its recordings locally, but the code is shared and the index is
    /// the cheaper thing to read on either.
    @ViewBuilder
    private var searchResults: some View {
        Group {
        if hits.isEmpty {
            // Not "no results" while it is still looking.
            if searched == query { ContentUnavailableView.search(text: query) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        } else {
            List {
                Section {
                    ForEach(hits) { hit in
                        Button {
                            path = [hit.sessionID]
                        } label: {
                            searchRow(hit)
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    let summary = engine.searchIndexSummary
                    Text("\(hits.count) result\(hits.count == 1 ? "" : "s") across "
                         + "\(summary.sessions) recording\(summary.sessions == 1 ? "" : "s"). "
                         + "Only transcribed recordings can be searched.")
                }
            }
        }
        }
        // Away from the main thread, and after a pause in the typing.
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let found = await engine.searchTranscripts(query)
            guard !Task.isCancelled else { return }
            hits = found
            searched = query
        }
    }

    private func searchRow(_ hit: TranscriptSearchHit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // The match highlighted in place, using the range the index
            // already computed rather than searching the string again here.
            Text(highlighted(hit))
                .font(.callout)
                .lineLimit(3)
            HStack(spacing: 8) {
                Text(hit.sessionTitle).lineLimit(1)
                Text(formatDuration(hit.mediaTime)).monospacedDigit()
                if hit.speaker != .unattributed {
                    Label(hit.speaker.displayName, systemImage: hit.speaker.symbolName)
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(SpeakerStyle.tint(for: hit.speaker))
                }
                Spacer(minLength: 0)
                Text(hit.sessionDate, format: .dateTime.day().month())
            }
            .font(.caption)
            .foregroundStyle(Palette.quiet)
        }
        .padding(.vertical, 2)
    }

    private func highlighted(_ hit: TranscriptSearchHit) -> AttributedString {
        var text = AttributedString(hit.context)
        guard let range = hit.matchRange,
              let lower = AttributedString.Index(range.lowerBound, within: text),
              let upper = AttributedString.Index(range.upperBound, within: text)
        else { return text }
        text[lower..<upper].font = .callout.bold()
        text[lower..<upper].foregroundColor = Palette.ink
        return text
    }

    // MARK: Selection

    @ToolbarContentBuilder
    private var selectionToolbar: some ToolbarContent {
        // Hidden during a selection, where the leading slot belongs to Select
        // All and starting an import over a set of ticked rows has no meaning.
        if !editMode.isEditing {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    isPickingImport = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(editMode.isEditing ? "Done" : "Edit") {
                withAnimation {
                    if editMode.isEditing {
                        editMode = .inactive
                        selection.removeAll()
                    } else {
                        editMode = .active
                    }
                }
            }
            .disabled(engine.sessions.isEmpty)
        }

        if editMode.isEditing {
            ToolbarItem(placement: .topBarLeading) {
                Button(isEverythingSelected ? "Deselect All" : "Select All") {
                    if isEverythingSelected {
                        selection.removeAll()
                    } else {
                        selection = Set(engine.sessions.map(\.id))
                    }
                }
            }
            ToolbarItem(placement: .bottomBar) {
                Button(role: .destructive) {
                    isConfirmingBulkDelete = true
                } label: {
                    // Text rather than a Label, because iOS 26's bottom bar
                    // renders a Label icon-only and `.labelStyle(.titleAndIcon)`
                    // does not override it — verified on screen, twice. That threw
                    // away the count, and the count is the point: "Delete 3" next
                    // to three ticked rows is the last check before the dialog,
                    // and a lone trash glyph says nothing about how much is going.
                    Text(selection.isEmpty ? "Delete" : "Delete \(selection.count)")
                }
                // Nothing selected means nothing to confirm. A live Delete button
                // over an empty selection would put a destructive dialog one tap
                // from a user who has not chosen anything yet.
                .disabled(selection.isEmpty)
            }
        }
    }

    private var isEverythingSelected: Bool {
        !engine.sessions.isEmpty && selection.count == engine.sessions.count
    }

    private var deleteConfirmationTitle: String {
        selection.count == 1
            ? "Delete this recording?"
            : "Delete \(selection.count) recordings?"
    }

    /// Names what is going when the list is short enough to read.
    ///
    /// The threshold exists because a dialog listing forty titles is scrolled
    /// past rather than read, and at that point the count plus the warning is the
    /// honest summary. Below it, the names are the thing that catches a real
    /// meeting sitting among the test recordings.
    private var deleteConfirmationMessage: String {
        let titles = engine.sessions
            .filter { selection.contains($0.id) }
            .map(\.title)
        let named = titles.count <= 4 && !titles.isEmpty
            ? titles.map { "“\($0)”" }.joined(separator: ", ") + ". "
            : ""
        return named + "The audio and any transcript will be deleted from this "
             + "iPhone. This cannot be undone."
    }

    private func performBulkDelete() {
        let doomed = selection
        // Playback holds a file that is about to go, and an AVAudioPlayer left
        // pointing at a deleted file keeps reporting itself as playing.
        if let playing = player.playingID, doomed.contains(playing) {
            player.stop()
        }
        // A pushed detail screen for a deleted session would be left showing a
        // recording that no longer exists, so it is popped first.
        if let open = path.last, doomed.contains(open) {
            path.removeAll()
        }
        engine.deleteSessions(doomed)
        selection.removeAll()
        withAnimation { editMode = .inactive }
    }

    private func row(for session: Session) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.title).font(.body.weight(.semibold)).lineLimit(2)
            Text("\(session.createdAt.formatted(.dateTime.weekday().day().month().hour().minute())), \(spokenLength(session.duration))").font(.subheadline).foregroundStyle(Palette.quiet)
            Label(state(of: session).text, systemImage: state(of: session).symbol).font(.footnote).foregroundStyle(Palette.quiet).labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func state(of session: Session) -> (text: String, symbol: String) {
        if let found = library.insights[session.id] {
            let open = found.insights.filter { $0.state == .open }, promises = open.count { $0.kind == .commitment }, decisions = open.count { $0.kind == .decision }
            let parts = [promises > 0 ? "\(promises) \(promises == 1 ? "promise" : "promises")" : nil, decisions > 0 ? "\(decisions) \(decisions == 1 ? "decision" : "decisions")" : nil].compactMap(\.self)
            return (parts.isEmpty ? "Nothing to do" : parts.joined(separator: ", "), "sparkles")
        }
        if MacLink.shared.isOnMac(session.id) { return ("Your Mac is working on it", "macbook") }
        return session.transcript.isEmpty ? ("Not written down yet", "circle.dotted") : ("Written down here", "text.alignleft")
    }
}

// MARK: - Detail

struct RecordingDetails: View {

    let session: Session
    let player: SessionPlayer

    @Environment(RecordingEngine.self) private var engine
    @State private var isTranscribing = false
    @State private var isConfirmingRetranscribe = false

    private var audioURL: URL? { engine.store.playbackURL(for: session) }

    /// True when running the recogniser here would throw away work the Mac
    /// did and this device cannot repeat.
    private var wouldReplaceAnImportedTranscript: Bool {
        session.isImported && !session.transcript.isEmpty
    }

    var body: some View {
        ScrollViewReader { proxy in
        List {
            Section {
                if let url = audioURL {
                    HStack(spacing: 16) {
                        Button {
                            player.toggle(url: url, id: session.id)
                        } label: {
                            Image(systemName: player.playingID == session.id
                                  ? "pause.circle.fill" : "play.circle.fill")
                                .font(.largeTitle)
                        }
                        .buttonStyle(.plain)
                        VStack(alignment: .leading) {
                            Text(formatDuration(session.duration)).monospacedDigit()
                            Text(ByteCountFormatter.string(fromByteCount: session.totalByteCount,
                                                           countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(Palette.quiet)
                        }
                        Spacer()
                        // Shares the audio file itself, not a copy Scribe made
                        // somewhere else. The session folder is already visible
                        // in Files because of UIFileSharingEnabled, so this is
                        // the same bytes by a shorter route.
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                    }
                } else {
                    Text("This recording has no audio track.")
                        .foregroundStyle(Palette.quiet)
                }
            }

            Section("Recording") {
                LabeledContent("Started",
                               value: session.createdAt.formatted(date: .abbreviated,
                                                                  time: .shortened))
                if let profile = session.captureProfile {
                    LabeledContent("Captured", value: profile.displayName)
                }
                if session.pauseCount > 0 {
                    LabeledContent("Pauses", value: "\(session.pauseCount)")
                }
                if let reason = session.stopReasonDescription {
                    LabeledContent("Stopped", value: reason)
                }
                if let holes = session.interruptionSummary {
                    Label(holes, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Palette.attention)
                }
            }

            // Provenance, and what it cost. Both halves are needed: the user
            // has to be able to tell an imported meeting from one this phone
            // made, and they have to be able to find out where the missing
            // audio went without concluding that Scribe lost it.
            if let record = session.importRecord {
                Section {
                    LabeledContent("Imported",
                                   value: record.importedAt.formatted(date: .abbreviated,
                                                                      time: .shortened))
                    LabeledContent("From the Mac") {
                        Text(record.sourceName)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } header: {
                    Text("Imported recording")
                } footer: {
                    Text((record.omissionSummary.map { $0 + " " } ?? "")
                         + "The original is still on the Mac in iCloud Drive; importing "
                         + "only read it.")
                }
            }

            Section {
                if let progress = transcribeProgress {
                    ProgressView(value: progress) {
                        Text("Transcribing…")
                    }
                } else {
                    Button {
                        // An imported transcript is the one thing on this
                        // phone that this phone cannot make again. It was
                        // produced on a Mac, off separate microphone and
                        // system-audio tracks that stayed there, so re-running
                        // whisper here would replace two labelled sides with
                        // one unattributable mix — and the Button says
                        // "Transcribe again", which sounds additive.
                        if wouldReplaceAnImportedTranscript {
                            isConfirmingRetranscribe = true
                        } else {
                            transcribe()
                        }
                    } label: {
                        Label(session.transcript.isEmpty ? "Transcribe" : "Transcribe again",
                              systemImage: "text.viewfinder")
                    }
                    .disabled(isTranscribing || engine.state != .idle)
                }
                // Whisper runs as a foreground pass here rather than during the
                // recording, which is a platform limit rather than a choice:
                // iOS refuses Metal to a backgrounded app, so a live pass could
                // not survive the screen locking.
                Text("Transcription runs while Scribe is open. Keep the screen on "
                     + "until it finishes — iOS does not allow the GPU to be used "
                     + "in the background."
                     + (wouldReplaceAnImportedTranscript
                        ? " This recording came from the Mac with a transcript already "
                          + "on it, and transcribing here would replace it."
                        : ""))
                    .font(.caption)
                    .foregroundStyle(Palette.quiet)
            } header: {
                Text("Transcript")
            }

            if !markers.isEmpty {
                Section {
                    ForEach(markers) { marker in
                        Button {
                            play(from: marker.mediaTime)
                        } label: {
                            HStack {
                                Label(formatDuration(marker.mediaTime),
                                      systemImage: "bookmark.fill")
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                                if let note = marker.note, !note.isEmpty {
                                    Text(note).foregroundStyle(Palette.quiet)
                                }
                                // Named only when it was not this device, so a
                                // marker tapped on the watch is distinguishable
                                // from one tapped here. The watch cannot add
                                // them yet; the model and this row are ready
                                // for when it can.
                                if marker.source != .phone {
                                    Text(marker.source.displayName)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer()
                                Image(systemName: "play.circle")
                                    .foregroundStyle(Palette.quiet)
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                engine.removeMarker(marker.id, from: session.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("Marked moments")
                } footer: {
                    Text("Tap a marker to play from that point. The ChatGPT "
                         + "hand-off can be pointed at these instead of the "
                         + "whole meeting.")
                }
                .id("markers")
            }

            ChatGPTHandoffSection(session: session)
        }
        .scrollContentBackground(.hidden)
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Replace the Mac’s transcript?",
                            isPresented: $isConfirmingRetranscribe,
                            titleVisibility: .visible) {
            Button("Transcribe Again", role: .destructive) { transcribe() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The Mac transcribed this recording from its microphone and system "
                 + "audio separately, which is what the speaker labels come from. "
                 + "Those tracks stayed on the Mac, so this iPhone can only "
                 + "transcribe the mix and the result will have no speaker labels. "
                 + "The current transcript is kept beside the recording as an "
                 + "archive, and the Mac's copy is untouched.")
        }
        #if DEBUG
        // As elsewhere in this app: the only way to photograph a section below
        // the fold without a UI test target.
        //
        //   xcrun simctl launch <udid> com.scribe.mobile -ScribeInitialTab \
        //     recordings -ScribeOpenFirstRecording YES -ScribeScrollToSection markers
        .onAppear {
            guard let anchor = UserDefaults.standard.string(forKey: "ScribeScrollToSection")
            else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                withAnimation { proxy.scrollTo(anchor, anchor: .top) }
            }
        }
        #endif
        }
    }

    private var markers: [Marker] {
        (session.markers ?? []).sorted { $0.mediaTime < $1.mediaTime }
    }

    private var attribution: SpeakerAttribution {
        SpeakerAttribution(session: session, segments: session.transcript)
    }

    /// The one line each marker belongs to.
    ///
    /// The last segment that had started by the time the marker was made,
    /// rather than every segment whose span contains it. Segments overlap in
    /// real transcripts — a two-pass or mixed decode routinely has one still
    /// running when the next begins — and a containment test lit up two lines
    /// for a single marker, which reads as two marks rather than one.
    private var markedSegmentIDs: Set<UUID> {
        let ordered = session.transcript.sorted { $0.startMediaTime < $1.startMediaTime }
        guard !ordered.isEmpty else { return [] }
        return Set(markers.compactMap { marker in
            // Falling back to the first segment covers a marker made in the
            // moment before anything had been transcribed.
            (ordered.last { $0.startMediaTime <= marker.mediaTime } ?? ordered.first)?.id
        })
    }

    /// Runs the recogniser over this recording, keeping whatever transcript is
    /// already there.
    ///
    /// The archive is written here rather than inside the engine because the
    /// engine's re-transcribe path is shared with the Mac, where the same
    /// safety net already exists at the call sites that need it. Failing to
    /// archive stops the pass: replacing an imported transcript with no way
    /// back is the outcome the confirmation exists to prevent, and doing it
    /// anyway because the backup failed would be worse than not transcribing.
    private func transcribe() {
        if wouldReplaceAnImportedTranscript {
            do {
                try engine.store.archiveTranscript(of: session)
            } catch {
                return
            }
        }
        isTranscribing = true
        Task {
            await engine.transcribeSession(session.id)
            isTranscribing = false
        }
    }

    private func play(from mediaTime: TimeInterval) {
        guard let url = audioURL else { return }
        player.play(url: url, id: session.id, from: mediaTime)
    }

    /// Only this session's progress. The coordinator runs one pass at a time
    /// and publishes which session it belongs to, so without the identity check
    /// every row would show the progress of whichever one is actually running.
    private var transcribeProgress: Double? {
        guard engine.transcription.reprocessingSessionID == session.id else { return nil }
        return engine.transcription.reprocessingProgress
    }
}
