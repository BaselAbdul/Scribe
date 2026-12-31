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
        transcription.displaySegments.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Text read off the screen during this recording.
    private var screenText: [ScreenTextEntry] {
        engine.settings.screenTextEnabled ? engine.liveScreenText : []
    }

    /// Speech and screen text in one list, in the order they happened.
    ///
    /// Interleaved rather than shown in a second panel, because the whole reason
    /// to capture a slide is to have it next to what was being said while it was
    /// up. A separate list would put the two things a scroll apart and leave the
    /// reader to do the join by timestamp.
    private var rows: [TimelineRow] {
        ScreenText.timeline(segments: segments, screenText: screenText)
    }

    /// What this recording can say about who is speaking.
    ///
    /// Recomputed as segments arrive rather than cached: a meeting can start
    /// with only the far side talking and become a two-way split the moment
    /// the user unmutes, and a header that settled on "Others only" at the
    /// first utterance would then be wrong for the rest of the call.
    private var attribution: SpeakerAttribution {
        SpeakerAttribution(captureProfile: engine.currentSession?.captureProfile,
                           trackSources: engine.currentSession?.tracks.map(\.source) ?? [],
                           segments: segments)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.large) {
            header
            content.frame(minHeight: 0, maxHeight: .infinity)
        }
        .frame(maxWidth: 820)
        .padding(.horizontal, Space.huge).padding(.top, Space.huge).padding(.bottom, Space.wide)
        .frame(maxWidth: .infinity)
        .sheet(isPresented: $isShowingModels) { modelSheet }
    }

    // MARK: Markers

    private var markers: [Marker] { engine.currentMarkers }

    /// Segments covered by a marker, so the transcript shows where they landed.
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
                           + (marker.note.map { " — \($0)" } ?? "")) {
                        jumpTo(marker)
                    }
                }
            } label: {
                Label(markers.count == 1 ? "1 marker" : "\(markers.count) markers",
                      systemImage: "bookmark.fill")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundStyle(Palette.ink)
            .help("Moments you flagged during this recording. Choose one to jump to it.")
        }
    }

    private func jumpTo(_ marker: Marker) {
        // Jumping stops the view chasing the tail, or the scroll would be
        // undone by the next segment to arrive.
        isFollowingTail = false
        markerJumpTarget = segments
            .filter { $0.startMediaTime <= marker.mediaTime + 1.5 }
            .max { $0.startMediaTime < $1.startMediaTime }?.id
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
            Text(subtitle).font(.system(size: 13)).foregroundStyle(Palette.quiet)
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
        case .idle: segments.isEmpty ? "Everything stays on this Mac." : "You will find it in Meetings."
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
            stateIndicator
            languageIndicator
            speakerIndicator
            whisperIndicator
            metrics
            Divider()
            Button("Models…") { isShowingDetails = false; isShowingModels = true }.help("Download or remove the speech models")
        }
        .padding(Space.large).frame(width: 340, alignment: .leading)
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
            .font(.caption)
            .foregroundStyle(Palette.quiet)
            .help(problem)
        }
    }

    private var stateIndicator: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(transcription.state.tint)
                .frame(width: 7, height: 7)
            Text(transcription.state.label)
                .font(.callout)
                .foregroundStyle(Palette.quiet)
        }
        .accessibilityElement()
        .accessibilityLabel("Transcription status: \(transcription.state.label)")
    }

    private var languageIndicator: some View {
        let language = transcription.committedLanguage
        return Label(language.displayName, systemImage: "character.bubble")
            .font(.caption)
            .foregroundStyle(language.tint)
            .help(transcription.lastRoutingRationale
                  ?? "The language new speech is currently being transcribed as.")
    }

    /// Says who the labels below belong to — or, far more often, that there
    /// are none and why.
    ///
    /// Shown in every state rather than only when a split exists. A transcript
    /// with no speaker labels and no explanation reads as a transcript that
    /// simply does not do speaker labels; the whole point of this feature is
    /// that "cannot" and "did not" are different, and only one of them is
    /// something the user can fix.
    private var speakerIndicator: some View {
        let attribution = self.attribution
        let symbol: String
        let tint: Color
        switch attribution.availability {
        case .split:
            symbol = "person.2.fill"
            tint = .secondary
        case .noTranscript:
            symbol = "person.2"
            tint = .secondary
        case .oneSideOnly, .mixedOnly, .microphoneOnlyCapture:
            symbol = "person.2.slash"
            tint = Palette.ink
        }
        return Label(attribution.headline, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(tint)
            .help(attribution.explanation + hintForRecoveringTheSplit(attribution))
    }

    /// The one actionable sentence, and only where it is actually actionable.
    ///
    /// Live, the fix is the "Transcribe from" setting; on a finished recording
    /// it is the separate-sides pass offered in the Recordings list. Saying
    /// either of those on a microphone-only recording would be promising
    /// something the hardware cannot deliver.
    private func hintForRecoveringTheSplit(_ attribution: SpeakerAttribution) -> String {
        switch attribution.availability {
        case .mixedOnly, .oneSideOnly:
            return "\n\nTo get both sides labelled, transcribe the recording again from "
                + "the Recordings list with “Transcribe Both Sides Separately”."
        case .split, .microphoneOnlyCapture, .noTranscript:
            return ""
        }
    }

    private var whisperIndicator: some View {
        let pending = transcription.metrics.pendingWhisperJobs
        return HStack(spacing: 12) {
            if transcription.isWhisperAvailable {
                Label("whisper ready", systemImage: "checkmark.seal")
                    .foregroundStyle(Palette.quiet)
                    .help("A model is on disk, so Urdu and Hindi come back in native script.")
            } else if needsModel {
                Label("no whisper model", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Palette.attention)
                    .help("Nothing is downloaded, so Urdu and Hindi will stay romanized.")
            } else {
                Label("whisper off", systemImage: "minus.circle")
                    .foregroundStyle(Palette.quiet)
                    .help("The engine setting is Apple only, so Urdu and Hindi stay romanized "
                          + "by choice rather than for want of a model.")
            }
            if pending > 0 {
                Label(pending == 1 ? "1 correction pending" : "\(pending) corrections pending",
                      systemImage: "clock")
                    .foregroundStyle(Palette.quiet)
                    .help("Utterances whose native-script version whisper.cpp is still working on.")
            }
        }
        .font(.caption)
    }

    /// A compact readout, not a panel: these numbers exist so the latency
    /// claims can be checked, not to be watched during a meeting.
    private var metrics: some View {
        let measured = transcription.metrics
        return HStack(spacing: 16) {
            metric("Segments", "\(transcription.segments.count)")
            metric("whisper mean",
                   measured.whisperInferences > 0
                   ? String(format: "%.1f s", measured.whisperMeanSeconds)
                   : "—")
            metric("Switches", "\(measured.switches.count)")
            if measured.droppedAudioFrames > 0 {
                metric("Dropped frames", "\(measured.droppedAudioFrames)")
            }
            Spacer(minLength: 0)
        }
        .font(.caption2)
        .monospacedDigit()
        .foregroundStyle(Palette.quiet)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
            Text(value).foregroundStyle(.primary)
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
        .help("Scribe detects the language itself. Pin one only if it is getting it "
              + "wrong — Automatic is the normal setting.")
    }

    private func reprocessing(_ progress: Double) -> some View {
        ProgressView(value: progress) {
            Text("Re-transcribing a saved recording")
        } currentValueLabel: {
            Text(progress.formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit()
        }
        .font(.caption)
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
        .font(.caption)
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
                            case .screen(let entry):
                                ScreenTextRow(entry: entry)
                                    .id(entry.id)
                            case .speech(let segment):
                                TranscriptSegmentRow(segment: segment,
                                                     speaker: attribution.speaker(for: segment)) { language in
                                    Task { await transcription.overrideLanguage(language, for: segment.id) }
                                }
                                .id(segment.id)
                                .background(alignment: .leading) {
                                    // A marked segment is tinted rather than
                                    // badged: the badges already carry speaker and
                                    // language, and a fourth would crowd them out.
                                    if markedSegmentIDs.contains(segment.id) {
                                        Rectangle()
                                            .fill(Palette.ink.opacity(0.16))
                                            .overlay(alignment: .leading) {
                                                Rectangle().fill(Palette.ink).frame(width: 3)
                                            }
                                    }
                                }
                            }
                        }
                        tailMarker(viewportBottom: viewport.frame(in: .global).maxY)
                    }
                    .padding(Space.card)
                }
                .background(Palette.page, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .onChange(of: markerJumpTarget) { _, target in
                    guard let target else { return }
                    withAnimation { proxy.scrollTo(target, anchor: .center) }
                    markerJumpTarget = nil
                }
                .onPreferenceChange(TailDistanceKey.self) { distance in
                    isFollowingTail = distance <= Self.followSlack
                }
                .onChange(of: tailKey) { _, _ in
                    guard isFollowingTail else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(Self.tailID, anchor: .bottom)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !isFollowingTail {
                        Button {
                            withAnimation { proxy.scrollTo(Self.tailID, anchor: .bottom) }
                        } label: {
                            Label("Jump to Latest", systemImage: "arrow.down.to.line")
                        }
                        .buttonStyle(.plain).font(.system(size: 13, weight: .medium))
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
                    Text(engine.state == .paused ? "The words will carry on when you do." : "The words appear here a few seconds after they are spoken.").font(.system(size: 14))
                }
            } else {
                Text("Press Record and everything that is said is written down here as it is spoken, in English, Urdu and Hindi.")
                    .font(.system(size: 14)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.medium) {
                    Button("Record", systemImage: "record.circle") { engine.start() }.buttonStyle(.ink).controlSize(.extraLarge).disabled(!engine.state.canStart)
                    Menu("Options") { RecordingOptions(engine: engine) }.fixedSize().controlSize(.large)
                }
            }
            warning
        }
        .card(padding: Space.wide)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var warning: some View {
        if !engine.settings.liveTranscriptionEnabled {
            Text("Writing while recording is switched off, so this stays empty. The words are written when you ask for them in Meetings.").font(.system(size: 13)).foregroundStyle(Palette.attention)
        } else if !transcription.isAppleEngineAvailable {
            Text("Writing while recording needs macOS 26 or later. The sound is still recorded, and can be written down afterwards.").font(.system(size: 13)).foregroundStyle(Palette.attention)
        } else if needsModel {
            HStack {
                Text("Without the speech model, Urdu and Hindi are written in Roman letters.").font(.system(size: 13)).foregroundStyle(Palette.attention)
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
        .frame(width: 540)
    }
}

extension TranscriptionCoordinator.State {

    var label: String {
        switch self {
        case .idle: "Not transcribing"
        case .preparing: "Starting…"
        case .running: "Listening"
        case .finishing: "Finishing…"
        case .unavailable: "Unavailable"
        }
    }

    var tint: Color {
        switch self {
        case .idle: .secondary
        case .preparing, .finishing: Palette.ink
        case .running: Palette.ink
        case .unavailable: Palette.ink
        }
    }
}
