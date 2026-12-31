import ScribeAudio
import ScribeUI
import SwiftUI

/// Shows the recorder's last error across the top of the main window.
///
/// It exists because `lastError` was previously only rendered in the menu bar
/// panel and the permissions pane, so an action started from the Recordings
/// list had nowhere to report to. Tapping Transcribe on a session that could
/// not be transcribed set the message and the user never saw it: the row went
/// into its working state, came back out, and the app said nothing either way.
///
/// Placed next to the other banners in the detail column so every pane gets it,
/// and dismissible rather than timed, because a failure the user has not read
/// yet should not disappear on its own.
@MainActor
struct ProblemBanner: View {

    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        if let message = engine.lastError {
            Banner(symbol: "exclamationmark.triangle.fill", tint: Palette.ink, text: message) { Button("Dismiss") { engine.dismissLastError() } }
        } else if let status = engine.statusMessage, engine.recoverableSessions.isEmpty {
            // Quiet while a recovery is offered. The banner for that says the same
            // thing with buttons, and two banners read as two problems.
            Banner(symbol: "info.circle", text: status) { Button("Dismiss") { engine.report(nil) } }
        }
    }
}
