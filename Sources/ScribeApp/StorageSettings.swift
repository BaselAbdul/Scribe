import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Where recordings are kept.
///
/// The reason this pane exists is the external disk: meetings accumulate, an
/// internal SSD fills up, and the answer should not be deleting them. So the
/// folder is a choice, and everything here is built around the one thing that
/// makes an external disk different from an internal one — it can be unplugged,
/// at any moment, including in the middle of a meeting.
///
/// That case is handled rather than warned about. If the chosen disk is not
/// there, recordings go to the default folder and the pane says so in plain
/// words. A recording that has nowhere to go is a meeting lost, and no storage
/// preference is worth that.
@MainActor
struct StorageSettings: View {

    @Environment(RecordingEngine.self) private var engine

    /// Both ends of a move, because by the time it is confirmed the engine has
    /// already adopted the new folder and the old one is no longer derivable.
    private struct PendingMove: Equatable {
        let from: URL
        let to: URL
        let count: Int
        let bytes: Int64
    }

    @State private var isMoving = false
    @State private var moveProgress: (done: Int, total: Int) = (0, 0)
    @State private var outcome: SessionRelocation.Outcome?
    @State private var pendingMove: PendingMove?
    @State private var errorMessage: String?

    private var settings: ScribeCore.Settings { engine.settings }

    private var current: URL { engine.store.root }
    private var isDefault: Bool { settings.recordingsDirectory == nil }

    var body: some View {
        Form {
            Section {
                LabeledContent("Folder") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(current.path(percentEncoded: false))
                            .textSelection(.enabled)
                            .font(.callout)
                        Text(isDefault ? "The default folder in your Documents."
                                       : volumeDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Button("Choose Folder…") { chooseFolder() }
                        .disabled(engine.state.isActive)
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.open(current)
                    }
                    if !isDefault {
                        Button("Use Default") { use(nil) }
                            .disabled(engine.state.isActive)
                    }
                }

                if engine.state.isActive {
                    Label("The folder cannot be changed while a recording is running.",
                          systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Recordings are saved in")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("""
                        Choosing a folder changes where new recordings are written. \
                        Recordings you have already made stay where they are, and \
                        Scribe offers to move them when you pick the new folder.
                        """)
                    Text("""
                        An external disk works as well as the internal one, with one \
                        difference worth knowing: if it is not connected when you start \
                        recording, Scribe saves to your Documents folder instead rather \
                        than refusing to record. It tells you here when that happens.
                        """)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if let problem = settings.storageLocationProblem {
                Section {
                    Label {
                        Text(problem)
                    } icon: {
                        Image(systemName: "externaldrive.trianglebadge.exclamationmark")
                            .foregroundStyle(Palette.ink)
                    }
                    .font(.callout)
                    Text("""
                        Reconnect the disk and Scribe will use it again for the next \
                        recording. Nothing has been deleted.
                        """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } header: {
                    Text("That folder cannot be reached")
                }
            }

            Section {
                LabeledContent("On this volume", value: freeSpaceDescription)
                LabeledContent("Recordings here", value: storedDescription)
                if isMoving {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: Double(moveProgress.done),
                                     total: Double(max(moveProgress.total, 1)))
                        Text("Moving \(moveProgress.done) of \(moveProgress.total)…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let outcome {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(outcome.summary).font(.callout)
                        ForEach(outcome.failures, id: \.name) { failure in
                            Text("\(failure.name): \(failure.reason)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Space")
            }
        }
        .formStyle(.grouped)
        .alert("Move your existing recordings?",
               isPresented: Binding(get: { pendingMove != nil },
                                    set: { if !$0 { pendingMove = nil } })) {
            Button("Move") {
                if let move = pendingMove { startMove(move) }
                pendingMove = nil
            }
            Button("Leave Them", role: .cancel) { pendingMove = nil }
        } message: {
            if let move = pendingMove {
                Text("""
                    \(move.count) recording\(move.count == 1 ? "" : "s") \
                    (\(byteDescription(move.bytes))) are in the old folder. Moving \
                    them keeps everything in one place. Leaving them means Scribe \
                    will only list the recordings in the new folder.
                    """)
            }
        }
        .alert("That folder cannot be used",
               isPresented: Binding(get: { errorMessage != nil },
                                    set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: Choosing

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where Scribe should save recordings."
        panel.directoryURL = current

        guard panel.runModal() == .OK, let chosen = panel.url else { return }

        // Its own folder inside whatever the user picked. Recordings are
        // directories named by UUID, and scattering those across the root of
        // someone's external disk would be rude and hard to undo.
        let destination = chosen.lastPathComponent == "Scribe"
            ? chosen
            : chosen.appendingPathComponent("Scribe", isDirectory: true)

        guard SessionStore.isUsable(destination) else {
            errorMessage = "Scribe cannot write to "
                         + "\(destination.path(percentEncoded: false)). Choose a "
                         + "folder you have permission to change."
            return
        }
        do {
            try FileManager.default.createDirectory(at: destination,
                                                    withIntermediateDirectories: true)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let old = current
        let survey = SessionRelocation.survey(old)
        use(destination)
        // Only worth asking when there is something to move.
        if survey.count > 0 {
            pendingMove = PendingMove(from: old, to: destination,
                                      count: survey.count, bytes: survey.bytes)
        }
    }

    private func use(_ url: URL?) {
        settings.recordingsDirectory = url
        engine.adoptStorageLocation()
        outcome = nil
    }

    private func startMove(_ move: PendingMove) {
        isMoving = true
        moveProgress = (0, move.count)

        Task.detached(priority: .userInitiated) {
            let result = SessionRelocation.move(from: move.from, to: move.to) { done, total in
                Task { @MainActor in moveProgress = (done, total) }
            }
            await MainActor.run {
                isMoving = false
                outcome = result
                engine.reloadSessions()
            }
        }
    }

    // MARK: Describing the disk

    private var volumeDescription: String {
        let values = try? current.resourceValues(forKeys: [.volumeNameKey,
                                                           .volumeIsRemovableKey])
        guard let name = values?.volumeName else { return "A folder you chose." }
        return values?.volumeIsRemovable == true
            ? "On \(name), which can be disconnected."
            : "On \(name)."
    }

    private var freeSpaceDescription: String {
        let values = try? current.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else {
            return "Unknown"
        }
        return "\(byteDescription(Int64(free))) free"
    }

    private var storedDescription: String {
        let survey = SessionRelocation.survey(current)
        guard survey.count > 0 else { return "None yet" }
        return "\(survey.count) recording\(survey.count == 1 ? "" : "s"), "
             + byteDescription(survey.bytes)
    }

    private func byteDescription(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
