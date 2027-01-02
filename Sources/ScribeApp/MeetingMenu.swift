import AppKit
import ScribeAudio
import ScribeCore
import ScribeInsight
import SwiftUI
import UniformTypeIdentifiers

/// Everything that can be done to a recording, the same wherever it is asked for.
@MainActor
struct MeetingMenu: View {
    var session: Session
    @Environment(RecordingEngine.self) private var engine
    @Environment(Assistant.self) private var assistant
    @Environment(\.meetingRequests) private var requests

    private var canTranscribe: Bool { engine.state == .idle && engine.transcription.state == .idle && !session.tracks.isEmpty }
    private var hasBothSides: Bool { session.tracks.contains { $0.source == .microphone } && session.tracks.contains { $0.source == .systemAudio } }

    var body: some View {
        Button("Rename…", systemImage: "pencil") { requests.rename(session) }
        Button("Ask About This Meeting…", systemImage: "questionmark.bubble") { assistant.askAbout(session.id) }.disabled(session.transcript.isEmpty)
        Button("Read It Again", systemImage: "sparkles") { assistant.understand(session.id) }.disabled(session.transcript.isEmpty)
        Divider()
        // The old transcript is kept as a file beside the recording every time.
        Section("Transcript") {
            Button("Improve With Every Recogniser", systemImage: "wand.and.sparkles") { engine.deepTranscripts?.enqueue(session.id, asked: true) }
                .disabled(engine.deepTranscripts?.isAvailable != true || session.tracks.isEmpty)
            Button(session.transcript.isEmpty ? "Write It Down" : "Write It Down Again", systemImage: "text.badge.plus") { transcribe(separately: false) }.disabled(!canTranscribe)
            if !engine.store.archivedTranscriptURLs(for: session.id).isEmpty {
                Button("Put Back the Earlier Transcript", systemImage: "arrow.uturn.backward") { engine.putBackTranscript(of: session.id) }.disabled(engine.state.isActive)
            }
            Button("Write Down Each Side Separately", systemImage: "person.2") { transcribe(separately: true) }.disabled(!canTranscribe || !hasBothSides)
        }
        Divider()
        Button("Show in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([engine.store.playbackURL(for: session) ?? engine.store.directory(for: session.id)])
        }
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive) { requests.delete(session) }
    }

    private func transcribe(separately: Bool) {
        Task { await engine.transcribeSession(session.id, separatingSpeakers: separately) }
    }
}

/// Writes a transcript to a file the user picked.
@MainActor
func exportTranscript(_ session: Session, as format: TranscriptExportFormat, engine: RecordingEngine) {
    let exporter = TranscriptExporter(scriptPreference: engine.settings.scriptPreference)
    let panel = NSSavePanel()
    panel.nameFieldStringValue = exporter.suggestedFileName(for: session, format: format)
    if let type = UTType(format.utTypeIdentifier) { panel.allowedContentTypes = [type] }
    panel.canCreateDirectories = true
    panel.message = "Choose where to save the \(format.displayName) transcript."
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
        try exporter.render(session.transcript, session: session, format: format).write(to: url, options: .atomic)
    } catch {
        engine.report("The transcript could not be saved there: \(error.localizedDescription)")
    }
}
