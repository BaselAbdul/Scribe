import AppKit
import ScribeAudio
import ScribeCore
import SwiftUI
import UniformTypeIdentifiers

/// The Export menu on a session row.
///
/// Three kinds of thing come out of a recording and they want different
/// destinations, which is why this is one menu rather than one button:
///
/// * a **transcript** in one text format, which goes to a file the user names;
/// * the **audio**, which is one file for the mix and a folder for the
///   separate microphone and system tracks;
/// * **everything**, which is a folder holding the audio, the transcript in
///   every format, the session metadata and a manifest.
///
/// Transcript-format export is handed back to the row rather than done here,
/// because the row already owns the save panel that names the file.
@MainActor
struct SessionExportMenu: View {

    @Environment(RecordingEngine.self) private var engine

    let session: Session
    /// Single-format transcript export, which the row performs through its own
    /// save panel.
    let onTranscriptFormat: (TranscriptExportFormat) -> Void

    @State private var failure: String?
    @State private var isWorking = false

    private var hasAudio: Bool { !session.tracks.isEmpty }
    private var hasSeparateTracks: Bool {
        session.tracks.contains { $0.source != .mixed }
    }

    var body: some View {
        Menu("Export") {
            Section("Transcript") {
                ForEach(TranscriptExportFormat.allCases, id: \.self) { format in
                    Button(format.displayName) { onTranscriptFormat(format) }
                        .disabled(session.transcript.isEmpty)
                }
            }

            Section("Audio") {
                Button("Mixed Audio…") { exportMixedAudio() }
                    .disabled(!hasAudio)
                Button("Separate Tracks…") { exportSeparateAudio() }
                    .disabled(!hasSeparateTracks)
                    .help(hasSeparateTracks
                          ? "Write the microphone and system-audio tracks as separate files"
                          : "This recording has only one audio track")
            }

            Section {
                Button("Everything…") { exportCombined() }
                    .disabled(!hasAudio)
                    .help("A folder with the audio, the transcript in every format, "
                          + "and the session metadata")
            }
        }
        .disabled(isWorking || !hasAudio && session.transcript.isEmpty)
        .fixedSize()
        .alert("Could Not Export", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    // MARK: Audio

    private func exportMixedAudio() {
        let exporter = SessionExporter(store: engine.store,
                                       scriptPreference: engine.settings.scriptPreference)
        let panel = NSSavePanel()
        panel.nameFieldStringValue =
            TranscriptExporter.sanitizedBaseName(session.title, reservingBytes: 4) + ".m4a"
        panel.allowedContentTypes = [.mpeg4Audio]
        panel.canCreateDirectories = true
        panel.message = "Choose where to save the mixed audio."
        guard panel.runModal() == .OK, let url = panel.url else { return }

        perform {
            // Straight to the file the panel returned: it has already settled
            // the name and the overwrite question.
            _ = try exporter.exportAudio(session, toFile: url)
            return url
        }
    }

    private func exportSeparateAudio() {
        guard let directory = chooseDirectory(
            message: "Choose a folder for the microphone and system-audio files.")
        else { return }

        let exporter = SessionExporter(store: engine.store,
                                       scriptPreference: engine.settings.scriptPreference)
        perform {
            _ = try exporter.exportAudio(session, layout: .separateTracks, to: directory)
            return directory
        }
    }

    // MARK: Combined

    private func exportCombined() {
        guard let parent = chooseDirectory(
            message: "Choose where to create the export folder.")
        else { return }

        let exporter = SessionExporter(store: engine.store,
                                       scriptPreference: engine.settings.scriptPreference)
        perform {
            try exporter.exportCombined(session, layout: .separateTracks,
                                        to: parent, overwrite: true).directory
        }
    }

    // MARK: Plumbing

    /// Defaults to `~/Documents/Scribe/Exports`, so a user who just presses
    /// Return lands somewhere sensible and inside the app's own folder.
    private func chooseDirectory(message: String) -> URL? {
        let exporter = SessionExporter(store: engine.store)
        let root = exporter.defaultExportRoot
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = root
        panel.prompt = "Export"
        panel.message = message
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// Runs an export off the main actor and reveals the result.
    ///
    /// Copying a multi-hour recording is tens of megabytes of read, hash and
    /// write, which is long enough to freeze the window if it ran here.
    private func perform(_ work: @escaping @Sendable () throws -> URL) {
        isWorking = true
        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try work()
                }.value
                isWorking = false
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                isWorking = false
                failure = error.localizedDescription
            }
        }
    }
}
