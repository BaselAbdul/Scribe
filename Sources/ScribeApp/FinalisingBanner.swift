import ScribeAudio
import ScribeCore
import SwiftUI

/// Says what the app is doing after a recording stops, and says that the audio
/// is already safe.
///
/// Stopping used to be one indivisible operation that did not return until the
/// transcript was final. On a real 7:25 meeting that was 123 seconds during
/// which the window did not redraw, the button did not respond, and the only
/// word on screen was "saving" — while the three audio files had been closed and
/// joined within thirty seconds of the button press. The recorder now goes idle
/// as soon as that is true, and this is what runs behind it.
///
/// The wording is deliberate on two counts. It leads with the audio being saved,
/// because that is the fact a user who has just recorded a meeting actually wants
/// and the only one worth interrupting them with. And it names the current phase
/// rather than showing a bare spinner, because "converting to native script — 12
/// left" is a thing a person can wait for, and an indeterminate spinner after a
/// meeting is a thing a person force-quits.
@MainActor
struct FinalisingBanner: View {

    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        if engine.isFinalisingTranscript { Banner(symbol: "text.badge.checkmark", text: "Saved. The last words are being written down.", detail: detail) {} }
    }

    private var detail: String {
        let phase = engine.finalisingDescription ?? "Working"
        return "\(phase). You can close this window or start another."
    }
}
