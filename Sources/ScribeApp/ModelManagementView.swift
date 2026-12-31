import AppKit
import ScribeAudio
import ScribeCore
import ScribeTranscribe
import ScribeUI
import SwiftUI

/// Downloading and removing the whisper.cpp weights.
///
/// Laid out as a plain stack rather than a `List` so it nests inside a
/// settings disclosure as readily as it fills a sheet. There are three models
/// and there will not be thirty, so nothing here needs to scroll on its own.
@MainActor
struct ModelManagementView: View {

    @Environment(RecordingEngine.self) private var engine

    @State private var progress: WhisperModelStore.Progress = .notStarted
    @State private var installedIDs: Set<String> = []
    @State private var partialBytes: [String: Int64] = [:]
    /// Which model the user pressed Download on in *this* copy of the view.
    @State private var downloadingID: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            preamble
            ForEach(WhisperModel.all) { model in
                if model.id != WhisperModel.all.first?.id { Divider() }
                row(model)
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            storage
        }
        .task { await followStore() }
    }

    // MARK: Copy

    private var preamble: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Native Urdu and Hindi script comes from whisper.cpp, which needs its "
                 + "weights on disk. The recommended model is a one-time "
                 + "\(WhisperModel.recommended.formattedSize) download; once it is "
                 + "installed, transcription runs entirely on this Mac and never touches "
                 + "the network again.")
            Text("A download resumes where it left off, and the installed weights are "
                 + "excluded from Time Machine because they can always be fetched again.")
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Rows

    private func row(_ model: WhisperModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.displayName)
                    .font(.headline)
                if installedIDs.contains(model.id) {
                    Label("Installed", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Palette.ink)
                }
                if engine.settings.whisperModelID == model.id {
                    Text("In use")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Palette.ink.opacity(0.18), in: Capsule())
                }
                Spacer(minLength: 8)
                Text(model.formattedSize)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Text(model.quality)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if isActive(model) {
                activity
            } else if let bytes = partialBytes[model.id] {
                Text("\(Format.bytes(bytes)) already fetched — a download will resume "
                     + "from there.")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }

            controls(model)
        }
    }

    @ViewBuilder
    private var activity: some View {
        switch progress {
        case .downloading(let fraction, let written, let total, let bytesPerSecond):
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: fraction)
                Text("\(Int((fraction * 100).rounded()))%"
                     + "  ·  \(Format.bytes(written)) of \(Format.bytes(total))"
                     + "  ·  \(Self.rate(bytesPerSecond))")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        case .verifying:
            Label("Checking the downloaded file…", systemImage: "checkmark.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .notStarted, .installed, .failed:
            EmptyView()
        }
    }

    @ViewBuilder
    private func controls(_ model: WhisperModel) -> some View {
        HStack(spacing: 8) {
            if isActive(model) {
                Button("Cancel") {
                    Task { await WhisperModelStore.shared.cancelDownload() }
                }
            } else if installedIDs.contains(model.id) {
                if engine.settings.whisperModelID != model.id {
                    Button("Use This Model") { engine.settings.whisperModelID = model.id }
                }
                Button("Delete", role: .destructive) { delete(model) }
            } else {
                Button(partialBytes[model.id] == nil ? "Download" : "Resume Download") {
                    download(model)
                }
                .disabled(isStoreBusy)
            }
        }
        .controlSize(.small)
    }

    /// Whether the progress stream is currently about `model`.
    ///
    /// The store publishes one stream for the whole app rather than one per
    /// model, because it only ever runs one download, so a row has to
    /// recognise itself in it. Matching on the total byte count is a stronger
    /// claim than remembering which button was pressed — the three models have
    /// distinct sizes, and this view can be opened while a download started
    /// from somewhere else is already running.
    private func isActive(_ model: WhisperModel) -> Bool {
        if case .downloading(_, _, let total, _) = progress { return total == model.byteCount }
        return downloadingID == model.id
    }

    private var isStoreBusy: Bool {
        switch progress {
        case .downloading, .verifying: true
        case .notStarted, .installed, .failed: downloadingID != nil
        }
    }

    private var storage: some View {
        HStack(spacing: 8) {
            Text(modelsDirectory.path(percentEncoded: false))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([modelsDirectory])
            }
            .controlSize(.small)
        }
    }

    /// `fileURL(for:)` is the store's one `nonisolated` accessor, so the folder
    /// can be named without awaiting the actor from inside a view body.
    private var modelsDirectory: URL {
        WhisperModelStore.shared
            .fileURL(for: WhisperModel.recommended)
            .deletingLastPathComponent()
    }

    private static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "—" }
        return String(format: "%.1f MB/s", bytesPerSecond / 1_000_000)
    }

    // MARK: Store

    private func followStore() async {
        await refreshInstalled()
        for await update in await WhisperModelStore.shared.progressUpdates() {
            progress = update
            switch update {
            case .downloading, .verifying:
                continue
            case .failed(let message):
                failure = message
                downloadingID = nil
                await refreshInstalled()
            case .notStarted, .installed:
                downloadingID = nil
                await refreshInstalled()
            }
        }
    }

    /// Installed state is asked of the store rather than tracked here, because
    /// a half-written file that merely exists does not count as installed and
    /// only the store knows the expected byte count.
    private func refreshInstalled() async {
        let store = WhisperModelStore.shared
        var installed: Set<String> = []
        var partial: [String: Int64] = [:]
        for model in WhisperModel.all {
            if await store.isInstalled(model) {
                installed.insert(model.id)
            } else {
                let bytes = await store.partiallyDownloadedBytes(for: model)
                if bytes > 0 { partial[model.id] = bytes }
            }
        }
        installedIDs = installed
        partialBytes = partial
    }

    private func download(_ model: WhisperModel) {
        failure = nil
        downloadingID = model.id
        Task {
            do {
                _ = try await WhisperModelStore.shared.download(model)
                // Asking for a 574 MB download is a clear enough statement of
                // intent that it also becomes the model the engine loads.
                engine.settings.whisperModelID = model.id
            } catch is CancellationError {
                // The store publishes `.notStarted` on cancellation, which is
                // what clears the row; a message here would be telling the
                // user what they just did.
            } catch {
                failure = error.localizedDescription
            }
            downloadingID = nil
            await refreshInstalled()
        }
    }

    private func delete(_ model: WhisperModel) {
        Task {
            do {
                try await WhisperModelStore.shared.delete(model)
            } catch {
                failure = error.localizedDescription
            }
            await refreshInstalled()
        }
    }
}
