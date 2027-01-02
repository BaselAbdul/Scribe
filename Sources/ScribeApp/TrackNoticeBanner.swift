import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Says that one side is not being heard, and what to do about it.
@MainActor
struct TrackNoticeBanner: View {
    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        if let notice = engine.trackNotice, engine.state.isActive {
            Banner(symbol: notice == .cannotHearOthers ? "speaker.slash" : "mic.slash", text: notice.title, detail: notice.advice) {
                if notice != .cannotHearOthers {
                    Button("Choose Microphone") { show("audio") }
                } else {
                    Button("Check Permission") { show("permissions") }
                }
                Button("It\u{2019}s Fine") { engine.dismissTrackNotice() }
            }
        }
    }

    private func show(_ pane: String) {
        engine.settings.settingsPane = pane
        engine.settings.selectedPane = "settings"
    }
}
