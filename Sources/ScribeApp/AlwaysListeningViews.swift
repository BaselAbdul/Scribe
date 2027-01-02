import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

/// The Always Listening controls, as they appear in the menu bar panel.
///
/// Given the top of the panel deliberately, above the transport. While the mode
/// is armed it is the more consequential of the two things this app can be
/// doing — the ordinary transport records when asked, and this one holds the
/// microphone open indefinitely and captures the machine's own audio alongside
/// it — so it is not something to go looking for under a disclosure triangle.
@MainActor
struct AlwaysListeningSection: View {

    let engine: RecordingEngine

    private var controller: AlwaysListeningController { engine.alwaysListening }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            Text(controller.statusLine)
                .font(.sized(.caption))
                .foregroundStyle(statusTint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            // What it captures, on the face of the panel and in every state
            // including off. "Always Listening" does not say what it listens
            // to, and the answer — the microphone plus everything this machine
            // is playing — is precisely the part somebody would want to know
            // before arming it, not after.
            Text(controller.mode.isArmed ? "It hears your microphone and everything your Mac plays." : "When on, it hears your microphone and everything your Mac plays.")
                .font(.sized(.caption2))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if controller.mode.isArmed {
                controls
                tally
            }
        }
        // In a box only while it is on. Otherwise it is in line with the rest.
        .padding(controller.mode.isArmed ? 10 : 0)
        .background(background)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(controller.mode.isArmed ? statusTint.opacity(0.45) : .clear)
        )
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: controller.mode.isArmed ? "ear.fill" : "ear")
                .foregroundStyle(statusTint)
            Text("Always Listening")
                .font(.sized(.callout).weight(.medium))
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(
                get: { controller.mode.isArmed },
                set: { $0 ? controller.turnOn() : controller.turnOff() }))
                .toggleStyle(.ink)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel("Always Listening")
        }
    }

    /// Pause and Off, kept as separate controls because the user asked for them
    /// to be separate things: pausing suspends capture with the mode still
    /// armed, turning it off exits the mode.
    private var controls: some View {
        HStack(spacing: 6) {
            if controller.mode == .paused {
                Button("Resume") { controller.resume() }
                    .buttonStyle(.ink)
                    .controlSize(.small)
            } else {
                Button("Pause") { controller.pause() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Button("Turn Off") { controller.turnOff() }
                .buttonStyle(.bordered)
                .controlSize(.small)
            Spacer(minLength: 0)
        }
    }

    /// What the mode has actually cost, in recordings and in bytes.
    ///
    /// Shown rather than hidden because the whole bargain of this feature is
    /// that it writes to the disk without being asked each time, and a user on
    /// a nearly-full volume is entitled to see the running total instead of
    /// discovering it later.
    @ViewBuilder
    private var tally: some View {
        if controller.conversationsCaptured > 0 || controller.emptyConversationsDiscarded > 0 {
            VStack(alignment: .leading, spacing: 2) {
                Text(capturedSummary)
                if controller.pendingTranscriptions > 0 {
                    Text("\(controller.pendingTranscriptions) waiting to be written down, when the room is quiet")
                }
                if controller.emptyConversationsDiscarded > 0 {
                    Text("\(controller.emptyConversationsDiscarded) without a word in them, not kept")
                }
            }
            .font(.sized(.caption2))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var capturedSummary: String {
        let noun = controller.conversationsCaptured == 1 ? "conversation" : "conversations"
        return "\(controller.conversationsCaptured) \(noun), "
             + Format.bytes(controller.bytesCaptured)
    }

    private var statusTint: Color {
        switch controller.mode {
        case .off: .secondary
        case .listening: Palette.ink
        case .capturing, .saving: Palette.ink
        case .paused, .yielding: Palette.ink
        case .blocked: Palette.ink
        }
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(controller.mode.isArmed ? statusTint.opacity(0.10) : Color.clear)
    }
}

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
