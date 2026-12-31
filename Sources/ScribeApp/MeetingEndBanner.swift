import ScribeAudio
import ScribeCore
import SwiftUI

/// The in-window half of "this meeting looks finished — shall I stop?".
///
/// The counterpart to `MeetingOfferBanner`, and deliberately not its mirror
/// image. That one is a question about starting, where the wrong answer costs a
/// click. This one is a question about stopping, where the wrong answer costs
/// the end of a recording that cannot be made again — so the recording keeps
/// running the whole time this is on screen, keeps running if it is ignored,
/// and keeps running if the user walks away and never answers at all.
///
/// "Keep Recording" is the default action, not "Stop". A banner that puts the
/// destructive answer under the return key is a banner that will eventually
/// take somebody's meeting.
@MainActor
struct MeetingEndBanner: View {

    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        if let offer = engine.meetingEndOffer {
            Banner(symbol: "video.slash", text: "\(offer.appName) has left the call", detail: subtitle) {
                Button("Stop and Save") { engine.acceptMeetingEndOffer() }
                Button("Keep Recording") { engine.declineMeetingEndOffer() }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
                    .help("Carries on, and does not ask again about this recording.")
            }
        }
    }

    /// What is about to happen, in seconds where there is a deadline.
    ///
    /// Read from the engine rather than counted down here, so the number on
    /// screen is the one the engine will act on rather than a second clock that
    /// can drift away from it.
    private var subtitle: String {
        guard let remaining = engine.meetingEndCountdownRemaining else {
            return "Still recording. Stop and save?"
        }
        let seconds = max(0, Int(remaining.rounded()))
        return "Still recording. Stopping in \(formatDuration(TimeInterval(seconds)))."
    }
}
