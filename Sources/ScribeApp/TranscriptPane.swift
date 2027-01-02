import AppKit
import ScribeAudio
import ScribeCore
import ScribeTranscribe
import ScribeUI
import SwiftUI

@MainActor
struct TranscriptPane: View {

    @Environment(RecordingEngine.self) private var engine

    /// Whether the view is still tracking the newest segment.
    ///
    /// Turned off by the user scrolling away from the bottom and back on by
    /// their scrolling back to it, so following is never something they have
    /// to fight: reading back over what was said five minutes ago should not
    /// be yanked away by the next utterance arriving.
    @State private var isFollowingTail = true
    @State private var markerJumpTarget: UUID?
    @State private var isShowingModels = false
    @State private var isShowingDetails = false

    private var transcription: TranscriptionCoordinator { engine.transcription }

    /// Blank segments are silences the recogniser emitted rather than anything
    /// to read, and a row with no text in it looks like a bug.
    private var segments: [TranscriptSegment] {
        // With Whisper writing, what is here first is a quick guess that it will replace.
        let isGuessing = transcription.isWhisperAvailable && engine.settings.transcriptionEngine == .whisperOnly && (engine.state.isActive || engine.isFinalisingTranscript)
        return transcription.displaySegments.compactMap { segment in
            guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            guard isGuessing, segment.isFinal, segment.engineIdentifier?.contains("whisper") != true else { return segment }
            var guess = segment
            guess.isFinal = false
            return guess
        }
    }

    /// Text read off the screen during this recording.
    private var screenText: [ScreenTextEntry] {
        engine.settings.screenTextEnabled ? engine.liveScreenText : []
    }

    private enum Row: Identifiable {
        case turn(LiveTurn), screen(ScreenTextEntry)
        var id: UUID { switch self { case .turn(let turn): turn.id; case .screen(let entry): entry.id } }
    }

    /// What was said and what was on the screen in one list, in the order they happened.
    ///
    /// In one list because the whole reason to keep a slide is to have it next to what was being
    /// said while it was up.
    private var rows: [Row] {
        let segments = segments
        let speakers = Dictionary(zip(segments.map(\.id), engine.liveSpeakers(of: segments)), uniquingKeysWith: { a, _ in a })
        var rows: [Row] = [], said: [TranscriptSegment] = []
        func speak() {
            rows += LiveTurn.make(said, speakers: said.map { speakers[$0.id] ?? .unattributed }).map(Row.turn)
            said = []
        }
        for one in ScreenText.timeline(segments: segments, screenText: screenText) {
            switch one {
            case .speech(let segment): said.append(segment)
            case .screen(let entry): speak(); rows.append(.screen(entry))
            }
        }
        speak()
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            header
            content.frame(minHeight: 0, maxHeight: .infinity)
            if engine.state.isActive { Notepad(folder: engine.currentSession.map { engine.store.directory(for: $0.id) }) { engine.mediaElapsed } }
        }
        .frame(maxWidth: 820)
        .padding(.horizontal, Space.huge).padding(.top, Space.huge).padding(.bottom, Space.wide)
        .frame(maxWidth: .infinity)
        .sheet(isPresented: $isShowingModels) { modelSheet }
    }

    // MARK: Markers

    private var markers: [Marker] { engine.currentMarkers }

    /// Lines covered by a marker, so the transcript shows where they landed.
    ///
    /// A marker is a point in time and a segment is a span, so the match is by
    /// containment with a little slack: the user presses the key just after the
    /// sentence that mattered, not during it.
    private var markedSegmentIDs: Set<UUID> {
        guard !markers.isEmpty else { return [] }
        var ids: Set<UUID> = []
        for marker in markers {
            let nearest = segments
                .filter { $0.startMediaTime <= marker.mediaTime + 1.5 }
                .max { $0.startMediaTime < $1.startMediaTime }
            if let nearest { ids.insert(nearest.id) }
        }
        return ids
    }

    @ViewBuilder
    private var markerIndicator: some View {
        if !markers.isEmpty {
            Menu {
                ForEach(markers) { marker in
                    Button(Markers.timecode(marker.mediaTime)
                           + (marker.note.map { ", \($0)" } ?? "")) {
                        jumpTo(marker)
                    }
                }
            } label: {
                Label(markers.count == 1 ? "1 marked" : "\(markers.count) marked",
                      systemImage: "bookmark.fill")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundStyle(Palette.ink)
            .help("Moments you marked. Choose one to go to it.")
        }
    }

    private func jumpTo(_ marker: Marker) {
        // Jumping stops the view chasing the tail, or the scroll would be
        // undone by the next segment to arrive.
        isFollowingTail = false
        markerJumpTarget = rows.last { if case .turn(let turn) = $0 { turn.start <= marker.mediaTime + 1.5 } else { false } }?.id
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.small) {
            HStack(alignment: .firstTextBaseline, spacing: Space.medium) {
                Text(headline).headline().accessibilityAddTraits(.isHeader)
                Spacer(minLength: Space.small)
                markerIndicator
                screenTextIndicator
                Button("Details", systemImage: "info.circle") { isShowingDetails = true }
                    .help("The language, the recognisers and how they are doing")
                    .popover(isPresented: $isShowingDetails, arrowEdge: .bottom) { details }
            }
            HStack(spacing: Space.medium) {
                Text(subtitle).font(.sized(13)).foregroundStyle(Palette.quiet)
                if engine.state == .idle, !segments.isEmpty, let last = engine.sessions.max(by: { $0.createdAt < $1.createdAt }) {
                    Button("Open This Meeting") { engine.revealSession(last.id) }.buttonStyle(.textLink).font(.sized(13, weight: .medium))
                }
            }
            if let progress = transcription.reprocessingProgress { reprocessing(progress) }
            messages
        }
    }

    private var headline: String {
        switch engine.state {
        case .idle: segments.isEmpty ? "Ready when you are" : engine.isFinalisingTranscript ? "Finishing the words" : "Recorded and saved"
        case .recording: "Listening"
        case .paused: "Paused"
        case .stopping: "Saving"
        }
    }

    private var subtitle: String {
        switch engine.state {
        case .idle: segments.isEmpty ? "Everything stays on this Mac." : "It is in Meetings."
        case .recording: engine.settings.systemAudioEnabled ? "You and everyone on the call are being recorded." : "Your microphone is being recorded."
        case .paused: "Nothing is being recorded until you press Resume."
        case .stopping: "This takes a moment."
        }
    }

    /// For somebody who wants to know, and out of the way of everybody else.
    private var details: some View {
        VStack(alignment: .leading, spacing: Space.medium) {
            languageOverride
            Divider()
            detail("Now heard", transcription.state == .running ? transcription.committedLanguage.displayName : "Nothing")
            detail("Lines so far", "\(segments.count)")
            if transcription.metrics.pendingWhisperJobs > 0 { detail("Being written again", "\(transcription.metrics.pendingWhisperJobs)") }
            detail("Urdu and Hindi", transcription.isWhisperAvailable ? "In their own letters" : needsModel ? "In Roman letters, until the speech model is here" : "In Roman letters, as chosen in Settings")
            Divider()
            Button("Speech Models…") { isShowingDetails = false; isShowingModels = true }.help("Download or remove the speech models")
        }
        .padding(Space.large).frame(width: 340, alignment: .leading)
    }

    private func detail(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).font(.sized(13))
            Spacer(minLength: Space.medium)
            Text(value).font(.sized(13)).foregroundStyle(Palette.quiet).multilineTextAlignment(.trailing).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    /// Says the screen is being read, and what is being read.
    ///
    /// In the header rather than tucked into settings, because an app holding the
    /// screen recording grant should be obvious about when it is using it. macOS
    /// shows that *something* is capturing; this says what.
    @ViewBuilder
    private var screenTextIndicator: some View {
        if engine.settings.screenTextShowsLiveIndicator,
           let target = engine.screenTextTarget {
            ScreenTextIndicator(target: target, entryCount: engine.liveScreenText.count)
        } else if engine.settings.screenTextEnabled,
                  let problem = engine.screenTextProblem,
                  engine.state.isActive {
            // A user who turned this on and is getting nothing needs to know
            // whether the permission is missing or the window simply is not open.
            HStack(spacing: 5) {
                Image(systemName: "text.viewfinder")
                Text(problem)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(.sized(.caption))
            .foregroundStyle(Palette.quiet)
            .help(problem)
        }
    }

    /// Deliberately reads as an option rather than a question.
    ///
    /// Automatic is the default, the normal state and right nearly always, so
    /// this is a quiet menu that says "Automatic" rather than a prominent
    /// control that implies the user owes the app a decision. It is still
    /// always present, because when the router is wrong the user is the only
    /// one who can tell.
    private var languageOverride: some View {
        Picker(selection: Binding(
            get: { transcription.pinnedLanguage },
            set: { transcription.pinLanguage($0) }
        )) {
            Text("Automatic").tag(TranscriptLanguage?.none)
            // `.hindustani` is a router-internal state that always resolves to
            // Urdu or Hindi before a segment is finalised, so offering it here
            // would be offering something the pipeline never emits.
            ForEach(TranscriptLanguage.allCases.filter { $0 != .hindustani }, id: \.self) { language in
                Text(language.displayName).tag(TranscriptLanguage?.some(language))
            }
        } label: {
            Text("Language")
        }
        .pickerStyle(.menu)
        .controlSize(.small)
        .fixedSize()
        .help("Scribe notices the language by itself. Choose one only if it gets it wrong.")
    }

    private func reprocessing(_ progress: Double) -> some View {
        ProgressView(value: progress) {
            Text("Writing down a saved recording")
        } currentValueLabel: {
            Text(progress.formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit()
        }
        .font(.sized(.caption))
    }

    @ViewBuilder
    private var messages: some View {
        if let status = transcription.statusMessage {
            message(status, symbol: "info.circle", tint: Palette.ink)
        }
        if let error = transcription.lastError {
            message(error, symbol: "exclamationmark.octagon.fill", tint: Palette.ink)
        }
    }

    private func message(_ text: String, symbol: String, tint: Color) -> some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.sized(.caption))
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Transcript

    @ViewBuilder
    private var content: some View {
        if segments.isEmpty {
            emptyState
        } else {
            transcriptList
        }
    }

    private static let tailID = "transcript-tail"

    private var transcriptList: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            switch row {
                            case .screen(let entry): ScreenTextRow(entry: entry).id(entry.id)
                            case .turn(let turn):
                                LiveTurnRow(turn: turn, isMarked: turn.segments.contains { markedSegmentIDs.contains($0.id) }) { language in
                                    Task { for segment in turn.segments { await transcription.overrideLanguage(language, for: segment.id) } }
                                }
                                .id(turn.id)
                            }
                        }
                        tailMarker(viewportBottom: viewport.frame(in: .global).maxY)
                    }
                    .padding(Space.card)
                }
                .background(Palette.page, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .onAppear { proxy.scrollTo(Self.tailID, anchor: .bottom) }
                .onChange(of: markerJumpTarget) { _, target in
                    guard let target else { return }
                    gently { proxy.scrollTo(target, anchor: .center) }
                    markerJumpTarget = nil
                }
                .onPreferenceChange(TailDistanceKey.self) { distance in
                    isFollowingTail = distance <= Self.followSlack
                }
                .onChange(of: tailKey) { _, _ in
                    guard isFollowingTail else { return }
                    gently(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(Self.tailID, anchor: .bottom)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !isFollowingTail {
                        Button {
                            gently { proxy.scrollTo(Self.tailID, anchor: .bottom) }
                        } label: {
                            Label("Jump to Latest", systemImage: "arrow.down.to.line")
                        }
                        .buttonStyle(.plain).font(.sized(13, weight: .medium))
                        .padding(.horizontal, Space.medium).frame(height: 32)
                        .floatingGlass(isInteractive: true)
                        .padding(Space.large)
                    }
                }
            }
        }
    }

    /// Reports how far the bottom of the transcript sits below the bottom of
    /// the viewport, which is what decides whether to keep following.
    ///
    /// Measured from layout rather than inferred from `onAppear`/`onDisappear`
    /// on an off-screen marker: `LazyVStack` keeps a margin of realised rows
    /// alive either side of the visible region and does not promise to
    /// discard them, so a marker's lifetime is not a reliable proxy for
    /// whether the user can see it.
    private func tailMarker(viewportBottom: CGFloat) -> some View {
        GeometryReader { marker in
            Color.clear.preference(key: TailDistanceKey.self,
                                   value: marker.frame(in: .global).maxY - viewportBottom)
        }
        .frame(height: 1)
        .id(Self.tailID)
    }

    private struct TailDistanceKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = nextValue()
        }
    }

    /// How far the transcript may run past the bottom of the viewport before
    /// following is treated as abandoned.
    ///
    /// Not zero. Appending a segment puts the tail below the fold for the
    /// moment between the transcript growing and the follow-up scroll, and a
    /// zero tolerance would read that as the user having scrolled away — after
    /// which the view would never scroll again. A segment is at most a few
    /// lines tall, so a deliberate scroll still clears this easily.
    private static let followSlack: CGFloat = 120

    /// Changes both when a segment is added and when the live tail grows: the
    /// volatile row keeps its identity while its text lengthens, and each new
    /// word pushes the bottom of the transcript further out of view.
    private var tailKey: String {
        // Screen text counts. A slide appearing while the user is at the bottom
        // of a live transcript should scroll into view the same way a new
        // sentence does, and keying only on speech meant it did not.
        let speech = segments.last.map { "\($0.id)-\($0.text.count)" } ?? ""
        let screen = screenText.last.map { "\($0.id)-\($0.text.count)" } ?? ""
        return speech + "|" + screen
    }

    // MARK: Empty state

    /// Says what will happen rather than that nothing has, and does not
    /// promise anything the current settings would not actually deliver.
    @ViewBuilder
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            if engine.state.isActive {
                HStack(spacing: Space.medium) {
                    LevelBars(level: max(engine.micLevel, engine.systemLevel), isLive: engine.state == .recording)
                    Text(engine.state == .paused ? "The words will carry on when you do." : "The words appear here a few seconds after they are spoken.").font(.sized(14))
                }
            } else {
                Text("Press Record and everything that is said is written down here as it is spoken, in English, Urdu and Hindi.")
                    .font(.sized(14)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.medium) {
                    Button("Record", systemImage: "record.circle") { engine.start() }.buttonStyle(.ink).controlSize(.extraLarge).disabled(!engine.state.canStart)
                    Menu { RecordingOptions(engine: engine) } label: { Text("Options") }.menuStyle(.button).help("Options for recording").accessibilityLabel("Options for recording").fixedSize().controlSize(.large)
                }
            }
            warning
        }
        .card(padding: Space.wide)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var warning: some View {
        if !engine.settings.liveTranscriptionEnabled {
            Text("Writing while recording is switched off, so this stays empty. The words are written when you ask for them in Meetings.").font(.sized(13)).foregroundStyle(Palette.attention)
        } else if !transcription.isAppleEngineAvailable {
            Text("Writing while recording needs macOS 26 or later. The sound is still recorded, and can be written down afterwards.").font(.sized(13)).foregroundStyle(Palette.attention)
        } else if needsModel {
            HStack {
                Text("Without the speech model, Urdu and Hindi are written in Roman letters.").font(.sized(13)).foregroundStyle(Palette.attention)
                Button("Get the Model…") { isShowingModels = true }
            }
        }
    }


    /// Only worth raising when the selected engine would have used whisper.
    /// Under `.appleOnly` the romanized text is the user's own choice, and
    /// nagging about a model would be nagging about a setting.
    private var needsModel: Bool {
        !transcription.isWhisperAvailable && engine.settings.transcriptionEngine.usesWhisper
    }

    // MARK: Models

    private var modelSheet: some View {
        VStack(spacing: 0) {
            ModelManagementView()
                .padding(20)
            Divider()
            HStack {
                Spacer()
                Button("Done") { isShowingModels = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 540).background(Palette.ground)
    }
}
