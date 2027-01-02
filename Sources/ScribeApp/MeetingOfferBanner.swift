import ScribeAudio
import ScribeCore
import SwiftUI

/// The in-window half of the offer to record a meeting that has just started.
///
/// The notification is the surface that actually reaches the user mid-join;
/// this is here so that the offer is still answerable when they come back to
/// Scribe, and so that someone who has refused notification permission is not
/// left with a feature that does nothing.
///
/// Three answers, not two. "Not now" is for this call; "Never for this app" is
/// for the browser that opened the microphone for something that was not a
/// meeting at all, which is the false positive this detection cannot avoid.
@MainActor
struct MeetingOfferBanner: View {

    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        if let offer = engine.meetingOffer {
            let what = offer.title.map { "“\($0)”" } ?? "this meeting"
            if let seconds = offer.startsIn {
                Banner(symbol: "record.circle", text: "Recording \(what) in \(seconds) \(seconds == 1 ? "second" : "seconds")", detail: "\(offer.appName) has opened the microphone, and you asked Scribe to record it by itself.") {
                    Button("Not This One") { engine.declineMeetingOffer() }.keyboardShortcut(.cancelAction)
                    Button("Record Now") { engine.acceptMeetingOffer() }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
                }
            } else {
                Banner(symbol: "video.badge.waveform", text: "Record \(what)?", detail: "\(offer.appName) has just opened the microphone.") {
                    Button("Never for This App") { engine.declineMeetingOfferAndSilenceApp() }
                        .help("Stops asking about \(offer.appName) until Scribe is opened again. The list of apps is in Settings.")
                    Button("Not Now") { engine.declineMeetingOffer() }
                    Button("Record") { engine.acceptMeetingOffer() }.buttonStyle(.ink).keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}
