import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI
import UniformTypeIdentifiers

/// Bringing a recording made on the Mac into this iPhone's library.
///
/// The whole feature is one sheet with four states, and the shape is chosen
/// around the one thing that makes this different from any other file import:
/// the bytes are not here yet. A Mac session in iCloud Drive shows the phone
/// its name, its date and its size while holding none of its audio, so
/// "import" means a network transfer of tens of megabytes that can take
/// minutes on a bad connection and can simply fail.
///
/// So the sheet reads `session.json` first — a few hundred kilobytes, quick
/// even over cellular — and shows the user what they picked *before* asking
/// for the expensive part. They see the meeting's real title, how long it is,
/// how many lines of transcript are coming, how many megabytes it will cost
/// and what will be left on the Mac, and can back out having downloaded almost
/// nothing.
@MainActor
@Observable
final class SessionImportModel: Identifiable {

    /// Identity for `.sheet(item:)`. One model per pick, so presenting the
    /// sheet by item rather than by a boolean means a second import cannot
    /// reuse the first one's half-finished state.
    nonisolated let id = UUID()

    enum Phase: Equatable {
        case reading
        case reviewing(SessionImport.Plan)
        case working(SessionImport.Status)
        case finished(Session)
        case failed(String)
        /// The user pressed Cancel. Distinct from `failed` because nothing
        /// went wrong and an error-shaped sheet would say otherwise.
        case cancelled
    }

    private(set) var phase: Phase = .reading

    /// The picked URL, kept because every step needs it and because the
    /// security-scoped access it carries has to be released against the same
    /// object it was taken on.
    private var picked: URL?
    private var isAccessing = false
    private var work: Task<Void, Never>?

    private let store: SessionStore

    init(store: SessionStore) {
        self.store = store
    }

    /// Reads what the user picked and works out what importing it would do.
    ///
    /// Takes security-scoped access straight away and holds it until the sheet
    /// closes. Taking it per-operation would be tidier and is wrong: the
    /// download loop and the copy happen across suspension points and iOS
    /// revokes the extension the moment the balanced stop is called, which
    /// turns a working import into a permissions error halfway through a
    /// 30 MB file.
    func begin(_ url: URL) {
        picked = url
        isAccessing = url.startAccessingSecurityScopedResource()
        phase = .reading
        work = Task { [store] in
            do {
                let plan = try await SessionImport.plan(for: url, into: store)
                guard !Task.isCancelled else { return }
                self.phase = .reviewing(plan)
            } catch is CancellationError {
                self.phase = .cancelled
            } catch {
                self.phase = .failed(Self.message(for: error))
            }
        }
    }

    /// Does the import the user has just agreed to.
    func confirm(_ plan: SessionImport.Plan, engine: RecordingEngine) {
        guard let url = picked else { return }
        phase = .working(SessionImport.Status(phase: .readingMetadata, fraction: 0))
        work = Task { [store] in
            do {
                let imported = try await SessionImport.perform(
                    plan, from: url, into: store,
                    progress: { status in
                        Task { @MainActor in
                            // Only while this is still the running import.
                            // A late tick from a cancelled one arriving after
                            // the sheet moved on would drag it backwards.
                            if case .working = self.phase { self.phase = .working(status) }
                        }
                    })
                guard !Task.isCancelled else { return }
                // The list is re-read rather than having the new session
                // pushed into it, so the badge, the search index and the row
                // all come from what is actually on disk.
                engine.reloadSessions()
                self.phase = .finished(imported)
            } catch is CancellationError {
                self.phase = .cancelled
            } catch {
                self.phase = .failed(Self.message(for: error))
            }
        }
    }

    /// Stops an import in flight. Safe at any point: the copy is assembled in
    /// a staging directory and thrown away, so the library never sees it.
    func cancel() {
        work?.cancel()
        work = nil
        phase = .cancelled
    }

    /// Releases the picker's grant. Called when the sheet goes away, including
    /// when it is swiped down mid-download.
    func finish() {
        work?.cancel()
        work = nil
        if isAccessing, let picked {
            picked.stopAccessingSecurityScopedResource()
            isAccessing = false
        }
        picked = nil
    }

    private static func message(for error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

// MARK: - The sheet

struct SessionImportSheet: View {

    let model: SessionImportModel
    /// Called with an imported session when the user asks to open it, so the
    /// recordings list can push straight to its transcript — which is the
    /// thing they came for and would otherwise have to go and find.
    let onOpen: (Session) -> Void

    @Environment(RecordingEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .reading:
                    waiting("Reading the recording’s details…")
                case .reviewing(let plan):
                    review(plan)
                case .working(let status):
                    working(status)
                case .finished(let session):
                    finished(session)
                case .failed(let message):
                    failed(message)
                case .cancelled:
                    ContentUnavailableView(
                        "Import cancelled",
                        systemImage: "xmark.circle",
                        description: Text("Nothing was copied onto this iPhone, and the "
                                          + "recording on the Mac is untouched."))
                }
            }
            .navigationTitle("Import Recording")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isBusy ? "Cancel" : "Done") {
                        if isBusy { model.cancel() } else { dismiss() }
                    }
                }
            }
            // Covers the swipe-down as well as the button, so the security
            // scope is always given back.
            .onDisappear { model.finish() }
            // The sheet is not dismissible by swipe while bytes are moving:
            // pulling it away mid-download reads as "put this in the
            // background", and what it would actually do is cancel.
            .interactiveDismissDisabled(isBusy)
        }
    }

    private var isBusy: Bool {
        switch model.phase {
        case .reading, .working: true
        default: false
        }
    }

    // MARK: States

    private func waiting(_ label: String) -> some View {
        VStack(spacing: 16) {
            ProgressView()
            Text(label).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// What was picked, before anything expensive happens.
    @ViewBuilder
    private func review(_ plan: SessionImport.Plan) -> some View {
        List {
            Section {
                LabeledContent("Recording", value: plan.source.title)
                LabeledContent("Recorded",
                               value: plan.source.createdAt.formatted(date: .abbreviated,
                                                                      time: .shortened))
                LabeledContent("Length", value: formatDuration(plan.source.duration))
                if let profile = plan.source.captureProfile {
                    LabeledContent("Captured", value: profile.displayName)
                }
            }

            // Named first among the contents, because the transcript is the
            // reason to import at all. The audio is already playable in Files;
            // this is not.
            Section("What comes across") {
                if plan.source.transcript.isEmpty {
                    Label("No transcript — this recording has not been transcribed",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Palette.ink)
                } else {
                    Label("\(plan.source.transcript.count) lines of transcript, with "
                          + "speaker labels and language tags",
                          systemImage: "text.alignleft")
                }
                if let markers = plan.source.markers, !markers.isEmpty {
                    Label("\(markers.count) marked moment\(markers.count == 1 ? "" : "s")",
                          systemImage: "bookmark.fill")
                }
                if !plan.sidecarFileNames.isEmpty {
                    Label("\(plan.sidecarFileNames.count) superseded transcript"
                          + "\(plan.sidecarFileNames.count == 1 ? "" : "s")",
                          systemImage: "clock.arrow.circlepath")
                }
                ForEach(plan.tracksToCopy) { track in
                    Label("\(track.fileName) — \(byteString(track.byteCount))",
                          systemImage: "waveform")
                }
                if plan.tracksToCopy.isEmpty && !plan.missingTrackFileNames.isEmpty {
                    Label("No audio — the recording's files are not in this folder. "
                          + "The transcript will still be imported.",
                          systemImage: "waveform.slash")
                        .foregroundStyle(Palette.ink)
                }
            }

            if let loss = plan.lossSummary {
                Section("What does not") {
                    Text(loss).font(.callout).foregroundStyle(.secondary)
                }
            }

            if let existing = plan.existing {
                Section {
                    Label("This recording is already on this iPhone", systemImage: "clock")
                        .foregroundStyle(Palette.ink)
                } footer: {
                    Text("Importing again replaces the copy here — "
                         + "\(existing.transcript.count) transcript line"
                         + "\(existing.transcript.count == 1 ? "" : "s") — with the Mac's, "
                         + "which is what you want if the Mac has transcribed it since. "
                         + "It does not create a second copy. The copy here is only "
                         + "removed once the new one has arrived in full.")
                }
            }

            Section {
                Button {
                    model.confirm(plan, engine: engine)
                } label: {
                    Label(plan.isAlreadyOnDevice
                          ? "Replace with the Mac’s copy" : "Import to this iPhone",
                          systemImage: "square.and.arrow.down")
                }
            } footer: {
                Text(plan.bytesToCopy > 0
                     ? "\(byteString(plan.bytesToCopy)) will be downloaded from iCloud. "
                       + "The recording on the Mac is only read, never changed."
                     : "The recording on the Mac is only read, never changed.")
            }
        }
    }

    private func working(_ status: SessionImport.Status) -> some View {
        VStack(spacing: 20) {
            // Determinate where there is a real number and a spinner where
            // there is not. An iCloud fetch spends its first seconds with
            // nothing to report and a bar invented for that time is a lie the
            // user is watching.
            if let fraction = status.fraction {
                ProgressView(value: fraction) {
                    Text(status.description)
                }
                .padding(.horizontal, 32)
            } else {
                ProgressView { Text(status.description) }
            }
            Text("Keep Scribe open. Nothing is added to your recordings until the "
                 + "whole meeting has arrived, so cancelling is safe.")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func finished(_ session: Session) -> some View {
        ContentUnavailableView {
            Label("Imported", systemImage: "checkmark.circle.fill")
        } description: {
            Text("“\(session.title)” is on this iPhone with "
                 + (session.transcript.isEmpty
                    ? "no transcript."
                    : "its \(session.transcript.count)-line transcript."))
        } actions: {
            Button("Open") {
                onOpen(session)
                dismiss()
            }
            .buttonStyle(.ink)
        }
    }

    private func failed(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Could not import", systemImage: "exclamationmark.icloud")
        } description: {
            Text(message)
        }
    }
}
