import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// What the deep transcript is doing, or why it changed nothing.
///
/// In the same strip as the other long jobs, and for the same reason: it runs for
/// minutes and nobody should have to wait for it.
@MainActor
struct DeepTranscriptBanner: View {

    @Environment(RecordingEngine.self) private var engine
    /// Dismissed by hand, until something else happens.
    @State private var dismissed: DeepTranscriptRunner.Status?
    /// Said once: that this happens by itself now, and where to stop it.
    @AppStorage("knowsItImproves") private var knows = false

    var body: some View {
        if let runner = engine.deepTranscripts, runner.status != dismissed, let message = message(for: runner.status, waiting: runner.pending.count) {
            switch runner.status {
            case .running(let id, _, let fraction):
                Banner(symbol: "wand.and.sparkles", text: message.title, detail: message.detail, progress: fraction) { Button("Stop") { runner.forget(id) }.help("Stops now. The transcript stays as it was.") }
            case .waitingForAudio(let id):
                Banner(symbol: "icloud.and.arrow.down", text: message.title, detail: message.detail) { Button("Stop") { runner.forget(id) } }
            case .failed:
                Banner(symbol: "exclamationmark.triangle.fill", tint: Palette.ink, text: message.title, detail: message.detail) { Button("Dismiss") { dismissed = runner.status } }
            default:
                Banner(symbol: "checkmark.circle.fill", tint: Palette.ink, text: message.title, detail: message.detail) { Button("Dismiss") { knows = true; dismissed = runner.status } }
            }
        }
    }

    private func message(for status: DeepTranscriptRunner.Status, waiting: Int) -> (title: String, detail: String)? {
        let queue = waiting > 0 ? " \(waiting) more waiting." : ""
        switch status {
        case .idle, .unavailable:
            return nil
        case .running(let id, let stage, let fraction):
            let doing = switch stage {
            case "echo": "Taking the call out of your microphone."
            case "people": "Telling people apart."
            case "recognising": "Listening again, \(Int(fraction * 100))% done."
            default: "Getting ready."
            }
            return ("Improving “\(title(of: id))”", doing + queue)
        case .waitingForAudio(let id):
            return ("Waiting for “\(title(of: id))”", "Its audio is being downloaded from iCloud." + queue)
        case .finished(let id):
            return ("“\(title(of: id))” is ready", (knows ? "The transcript it replaced is kept beside the recording."
                : "Scribe now listens to every meeting a second time, carefully, when it is over. To stop that, open Settings, Intelligence. The transcript it replaced is kept.") + queue)
        case .failed(let id, let reason):
            return ("“\(title(of: id))” was not changed", reason + queue)
        }
    }

    private func title(of id: UUID) -> String {
        engine.sessions.first { $0.id == id }?.title ?? "a recording"
    }
}
