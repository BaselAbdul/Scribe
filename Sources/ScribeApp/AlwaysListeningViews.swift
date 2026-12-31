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
                .font(.caption)
                .foregroundStyle(statusTint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            // What it captures, on the face of the panel and in every state
            // including off. "Always Listening" does not say what it listens
            // to, and the answer — the microphone plus everything this machine
            // is playing — is precisely the part somebody would want to know
            // before arming it, not after.
            Text("Records your microphone and your computer's audio")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if controller.mode.isArmed {
                controls
                tally
            }
        }
        .padding(10)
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
                .font(.callout.weight(.medium))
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
                    Text("\(controller.pendingTranscriptions) waiting to be transcribed "
                       + "— runs when the room is quiet")
                }
                if controller.emptyConversationsDiscarded > 0 {
                    Text("\(controller.emptyConversationsDiscarded) discarded as silence")
                }
            }
            .font(.caption2)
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
                Text("Retention")
            } footer: {
                Text(retentionExplanation)
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Stepper(value: Binding(
                    get: { engine.settings.alwaysListeningSplitSilence },
                    set: { engine.settings.alwaysListeningSplitSilence = $0 }
                ), in: 5...600, step: 5) {
                    LabeledContent("Split conversations after") {
                        Text("\(Int(engine.settings.alwaysListeningSplitSilence))s of silence")
                            .monospacedDigit()
                    }
                }
                LabeledContent("Stop below") {
                    Text(ByteCountFormatter.string(
                        fromByteCount: engine.settings.alwaysListeningReserveBytes,
                        countStyle: .file))
                }
            } header: {
                Text("Behaviour")
            } footer: {
                Text("A gap that long ends the current conversation and saves it; the next "
                   + "person to speak starts a new one. Always Listening records both your "
                   + "microphone and your computer's own audio, so a call is captured from "
                   + "both ends rather than only yours — everything audible on this Mac, "
                   + "including anything else playing at the time. It writes nothing to "
                   + "disk while the room is quiet, and about 46 MB for each hour of "
                   + "actual conversation. It stops on its own well before the disk is "
                   + "full, because nobody is watching it. macOS shows an orange dot in "
                   + "the menu bar for as long as the microphone is open.")
                    .font(.caption).foregroundStyle(.secondary)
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
            return "Nothing is deleted automatically. Always Listening will accumulate "
                 + "indefinitely if you leave it armed."
        }
        return "Recordings Always Listening made on its own are deleted after \(days) days. "
             + "Recordings you started yourself are never deleted automatically, however "
             + "old they get."
    }
}
