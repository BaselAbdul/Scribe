import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Offers to reassemble recordings that were interrupted rather than stopped.
///
/// Shown as a banner across the top of the window rather than as a modal on
/// launch, for two reasons. A modal on launch is the thing a user dismisses
/// without reading, and this is the one dialog in the app where doing that
/// costs them a meeting. And recovery has to wait for the recorder to be idle,
/// so it cannot be forced at an arbitrary moment anyway.
///
/// Nothing here is destructive. Dismissing leaves every file exactly where it
/// is, and the offer comes back on the next launch.
@MainActor
struct RecoveryBanner: View {

    @Environment(RecordingEngine.self) private var engine

    /// The recording a Discard confirmation is currently about. Held here
    /// rather than passed through the dialog because the confirmation outlives
    /// the row that raised it.
    @State private var pendingDiscard: SessionRecovery.Orphan?

    var body: some View {
        offer
        unrecoverable
    }

    // MARK: - Recordings that can still be reassembled

    @ViewBuilder
    private var offer: some View {
        if !engine.recoverableSessions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "arrow.counterclockwise.circle")
                        .font(.sized(.title2))
                        .foregroundStyle(Palette.ink)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(headline)
                            .font(.sized(.headline))
                        // `lineLimit`, and emphatically not
                        // `.fixedSize(horizontal: false, vertical: true)`.
                        //
                        // That modifier was here, and it made the whole window
                        // unusable. `fixedSize` vertically means "never
                        // compress me", so when the enclosing VStack asked this
                        // banner for an ideal height without yet having a width
                        // to offer, the string wrapped to almost nothing and
                        // reported about a thousand points of height. The stack
                        // added that to the sessions list, the
                        // NavigationSplitView grew to 1858 points inside an
                        // 800-point window, and the window centred the result --
                        // which pushed the sidebar, this banner and the
                        // recording bar above the top edge and left the list
                        // apparently unable to scroll upwards, the rows above
                        // being outside the window rather than scrolled out of
                        // view.
                        //
                        // Measured, not guessed: with this banner the split view
                        // came to 1810 points and with it replaced by a line
                        // limit, 809 -- the window's own height. Every other
                        // banner measured 809 either way.
                        //
                        // It also explains the timing. The banner only appears
                        // when there is something to recover, so the window
                        // broke when a recording was interrupted and looked
                        // fine again whenever there was not.
                        Text("The sound is still on this Mac, in pieces. Recovering puts them back together.")
                            .font(.sized(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }

                    Spacer(minLength: 8)

                    if engine.isRecovering {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button("Recover") {
                            Task { await engine.recoverAllSessions() }
                        }
                        .buttonStyle(.ink)
                        .disabled(engine.state != .idle)
                        .help(engine.state == .idle
                              ? "Join the segments and restore these recordings"
                              : "Stop the current recording first")

                        Button("Not Now") { engine.dismissRecovery() }
                            .help("Ask again next time Scribe opens")
                    }
                }

                // Bounded, because this is a banner and not a pane. One line per
                // orphan is right for the handful this normally finds, and a
                // library that came back from a crash with thirty of them would
                // otherwise grow the banner past the height of the window --
                // which is exactly the failure the caption above caused, from a
                // different direction.
                ForEach(engine.recoverableSessions.prefix(Self.listLimit)) { orphan in
                    Text(describe(orphan))
                        .font(.sized(11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if engine.recoverableSessions.count > Self.listLimit {
                    Text("· and \(engine.recoverableSessions.count - Self.listLimit) more")
                        .font(.sized(11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Palette.page.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { GlassRim(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
            .padding(.horizontal, 16).padding(.top, 8)
        }
    }

    // MARK: - Recordings recovery has already failed on

    /// Names the recordings a reassembly could not rescue, with the reason and
    /// something the user can actually do.
    ///
    /// This exists because the app used to say nothing at all here. Recovery
    /// ran, produced no audio, wrote a report into the status line, and the
    /// rescan that followed replaced that report with a fresh offer to recover
    /// the same recording — so the Recover button spun, finished, and left the
    /// window looking untouched. A failure the user cannot see is worse than
    /// the failure itself.
    @ViewBuilder
    private var unrecoverable: some View {
        if !engine.unrecoverableSessions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.sized(.title2))
                        .foregroundStyle(Palette.ink)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(engine.unrecoverableSessions.count == 1
                             ? "A recording could not be recovered"
                             : "\(engine.unrecoverableSessions.count) recordings could not be recovered")
                            .font(.sized(.headline))
                        // Same `lineLimit` discipline as the offer above: an
                        // unbounded, vertically fixed string in this stack is
                        // what once grew the split view past the window.
                        Text("Their files have not been touched. Scribe will not ask about "
                             + "them again unless you choose to try once more.")
                            .font(.sized(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }

                    Spacer(minLength: 8)
                }

                ForEach(engine.unrecoverableSessions.prefix(Self.listLimit)) { orphan in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(orphan.title)
                            .font(.sized(.caption))
                            .fontWeight(.medium)
                        if let failure = orphan.failure {
                            // The reason verbatim: what was attempted and why
                            // it failed, in the words SessionRecovery wrote for
                            // the user rather than a code.
                            Text(failure.reason)
                                .font(.sized(11))
                                .foregroundStyle(.secondary)
                                .lineLimit(6)
                                .textSelection(.enabled)
                            Text("\(failure.segmentCount) segment(s), "
                                 + "\(Format.bytes(failure.byteCount)) still on disk · tried "
                                 + Format.timestamp(failure.attemptedAt))
                                .font(.sized(11))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                        }

                        HStack(spacing: 8) {
                            Button("Reveal in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([orphan.directory])
                            }
                            Button("Try Again") { engine.retryRecovery(of: orphan) }
                                .help("Put this recording back in the offer and attempt it again")
                            Button("Discard…") { pendingDiscard = orphan }
                                .help("Delete this recording's files")
                        }
                        .controlSize(.small)
                        .font(.sized(11))
                    }
                    .padding(.vertical, 2)
                }
                if engine.unrecoverableSessions.count > Self.listLimit {
                    Text("· and \(engine.unrecoverableSessions.count - Self.listLimit) more")
                        .font(.sized(11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Palette.page.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { GlassRim(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) }
            .padding(.horizontal, 16).padding(.top, 8)
            // Destructive and irreversible, so it is confirmed and names what
            // goes. Recovery never reaches this without the user asking.
            .confirmationDialog("Discard this recording?",
                                isPresented: .init(get: { pendingDiscard != nil },
                                                   set: { if !$0 { pendingDiscard = nil } }),
                                titleVisibility: .visible) {
                if let orphan = pendingDiscard {
                    Button("Move \(Format.bytes(orphan.byteCount)) to Trash", role: .destructive) {
                        engine.discardUnrecoverableSession(orphan)
                        pendingDiscard = nil
                    }
                }
                Button("Cancel", role: .cancel) { pendingDiscard = nil }
            } message: {
                if let orphan = pendingDiscard {
                    Text("“\(orphan.title)” and its \(orphan.segmentCount) segment file(s) go "
                         + "to the Trash. Scribe could not read the audio in them, but it is "
                         + "still the only copy — so you can get it back until you empty the "
                         + "Trash.")
                }
            }
        }
    }

    /// How many interrupted recordings to name individually before summarising.
    private static let listLimit = 4

    private var headline: String {
        let count = engine.recoverableSessions.count
        return count == 1
            ? "A recording was interrupted before it could be saved"
            : "\(count) recordings were interrupted before they could be saved"
    }

    /// Segment count and an estimate, because "3 files" tells the user nothing
    /// about whether it is worth recovering and "about 14 minutes" does.
    private func describe(_ orphan: SessionRecovery.Orphan) -> String {
        let sources = orphan.sources.map(\.displayName).joined(separator: " + ")
        let estimate = orphan.estimatedDuration(
            bitRatePerSource: engine.settings.bitRatePerSource)
        return "· \(orphan.title) — \(orphan.segmentCount) segment(s), "
             + "\(sources), about \(formatDuration(estimate)), "
             + Format.bytes(orphan.byteCount)
    }
}
