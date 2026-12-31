import ScribeCore
import SwiftUI

/// How a capture path and a speaker label are drawn.
///
/// Here rather than in either app because both draw them and they have to
/// agree. The user is in ink and everybody else is quieter, and which side a line
/// came from is always told by a symbol as well.
public enum SpeakerStyle {

    public static func tint(for source: AudioSource) -> Color {
        switch source {
        case .microphone: Palette.ink
        case .systemAudio, .mixed: Palette.quiet
        }
    }

    public static func tint(for speaker: Speaker) -> Color {
        switch speaker {
        case .you: tint(for: .microphone)
        case .others: tint(for: .systemAudio)
        case .unattributed: .secondary
        }
    }

    public static func symbol(for source: AudioSource) -> String {
        switch source {
        case .microphone: "mic.fill"
        case .systemAudio: "speaker.wave.2.fill"
        case .mixed: "waveform"
        }
    }
}
