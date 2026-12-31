import ScribeAudio
import ScribeCore
import SwiftUI

/// Progress of a bulk transcript repair, in the same strip as everything else
/// the app has to say.
///
/// Modelled on `FinalisingBanner` for the same reason it exists: this runs for
/// long enough that a modal would be a hostage situation, and the user has to
/// be able to keep recording, reading and exporting while it works. It is a
/// banner rather than a sheet so that "still going" is available at a glance
/// and never in the way.
///
/// A count and the current recording's name, never a bare spinner. Twenty-three
/// recordings at roughly a minute each is long enough that the only useful
/// question is "how much longer", and an indeterminate spinner is the thing
/// people force-quit.
@MainActor
struct BulkTranscriptionBanner: View {

    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        if let progress = engine.bulkProgress {
            Banner(symbol: "text.badge.checkmark", text: progress.isStopping ? "Stopping after this one" : "Repairing transcripts that are missing your voice", detail: progress.detail,
                   progress: Double(progress.completed + progress.failed) / Double(max(1, progress.total))) {
                Button("Stop") { engine.stopBulkRetranscription() }.disabled(progress.isStopping).help("Finishes the one being done now, then stops. Everything already done is kept.")
            }
        }
    }
}
