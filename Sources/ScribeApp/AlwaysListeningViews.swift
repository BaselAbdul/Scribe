import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// Always Listening's settings.
///
/// Retention is the one that matters, and its explanation is written out in
/// full rather than left to a unit label: "deleted after 14 days" is a promise
/// about the user's recordings, and so is the sentence next to it saying which
/// recordings it does not apply to.
struct AlwaysListeningSettings: View {

    @Environment(RecordingEngine.self) private var engine

    var body: some View {
        Form {
            Section {
                Stepper(value: Binding(
                    get: { engine.settings.alwaysListeningRetentionDays },
                    set: { engine.settings.alwaysListeningRetentionDays = $0 }
                ), in: 0...365) {
                    LabeledContent("Keep recordings for") {
                        Text(retentionDescription).monospacedDigit()
                    }
                }
            } header: {
                Text("How long")
            } footer: {
                Text(retentionExplanation)
                    .font(.sized(.caption)).foregroundStyle(.secondary)
            }

            Section {
                Stepper(value: Binding(
                    get: { engine.settings.alwaysListeningSplitSilence },
                    set: { engine.settings.alwaysListeningSplitSilence = $0 }
                ), in: 5...600, step: 5) {
                    LabeledContent("A conversation ends after") {
                        Text("\(Int(engine.settings.alwaysListeningSplitSilence)) seconds of silence")
                            .monospacedDigit()
                    }
                }
                LabeledContent("Stops when the disk has less than") {
                    Text(ByteCountFormatter.string(
                        fromByteCount: engine.settings.alwaysListeningReserveBytes,
                        countStyle: .file))
                }
            } header: {
                Text("How it works")
            } footer: {
                Text("It hears your microphone and everything your Mac plays, and keeps only conversations. While the room is quiet nothing is saved. An hour of talking takes about 46 MB. Your Mac shows an orange dot in the menu bar for as long as it is on.")
                    .font(.sized(.caption)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var retentionDescription: String {
        let days = engine.settings.alwaysListeningRetentionDays
        if days == 0 { return "forever" }
        return days == 1 ? "1 day" : "\(days) days"
    }

    private var retentionExplanation: String {
        let days = engine.settings.alwaysListeningRetentionDays
        if days == 0 {
            return "Nothing is deleted. The recordings pile up for as long as it is on."
        }
        return "Only what Always Listening recorded by itself is deleted then. What you recorded yourself is never deleted."
    }
}
