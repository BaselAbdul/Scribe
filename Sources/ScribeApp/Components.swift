import AppKit
import ScribeAudio
import ScribeCore
import ScribeUI
import SwiftUI

// MARK: - Level meter

/// A plain horizontal RMS bar.
///
/// Deliberately undecorated: during a meeting the only question is "is audio
/// arriving from this source", which a bar answers at a glance and a numeric
/// dB readout does not. `RecordingEngine` already smooths the value, so no
/// extra damping is applied here beyond a short animation.
@MainActor
struct LevelMeter: View {

    let title: String
    let systemImage: String
    let level: Float
    /// Whether this source is switched on at all. A disabled source is dimmed
    /// rather than hidden, so the user can see that it is deliberately off.
    let isEnabled: Bool
    var showsTitle: Bool = true
    /// Set when the source is switched on but is deliberately not being
    /// recorded right now — muted, or waiting for a device to come back.
    ///
    /// A third state rather than reusing `isEnabled`, because the two are
    /// different questions and conflating them is how a user ends up unsure
    /// whether they are being recorded. "Off in settings" is a decision made
    /// once; "muted" is a decision made this minute and undone in a second.
    /// The bar is replaced by the reason rather than sitting at zero, because
    /// a flat meter is exactly what a broken microphone also looks like.
    var suspendedNote: String? = nil

    private var fraction: CGFloat { CGFloat(min(max(level, 0), 1)) }

    var body: some View {
        HStack(spacing: 8) {
            if showsTitle {
                Label(title, systemImage: symbol)
                    .font(.sized(.caption))
                    .frame(width: 108, alignment: .leading)
            } else {
                Image(systemName: symbol)
                    .font(.sized(.caption))
                    .frame(width: 13)
                    .help(suspendedNote.map { "\(title): \($0)" } ?? title)
            }

            if let suspendedNote {
                Text(suspendedNote)
                    .font(.sized(.caption2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(1, geometry.size.width * fraction))
                    }
                }
                .frame(height: 6)
                .animation(.linear(duration: 0.08), value: fraction)
            }
        }
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement()
        .accessibilityLabel("\(title) input level")
        .accessibilityValue(suspendedNote ?? "\(Int(fraction * 100)) percent")
    }

    /// The slashed variant while suspended, so the state reads at a glance
    /// rather than only from a meter that happens to be flat.
    private var symbol: String {
        guard suspendedNote != nil else { return systemImage }
        return systemImage == AudioSource.microphone.symbol ? "mic.slash" : "speaker.slash"
    }

    private var barColor: Color {
        isEnabled ? Palette.ink : Palette.silver
    }
}

// MARK: - State presentation

extension RecordingState {

    var label: String {
        switch self {
        case .idle: "Ready"
        case .recording: "Recording"
        case .paused: "Paused"
        case .stopping: "Saving…"
        }
    }

    var tint: Color {
        switch self {
        case .idle, .paused: Palette.quiet
        case .recording, .stopping: Palette.ink
        }
    }

    var menuBarSymbol: String {
        switch self {
        case .idle: "waveform"
        case .recording: "record.circle.fill"
        case .paused: "pause.circle.fill"
        case .stopping: "arrow.down.circle"
        }
    }
}

extension AudioSource {

    /// Paired with `symbol` everywhere it is used, never on its own: which
    /// side of a conversation a line came from is information the transcript
    /// has to carry to a colour-blind reader too.
    ///
    /// Both of these live in `ScribeUI` now, because the phone draws the same
    /// badges and the two platforms have to agree on the legend.
    var symbol: String { SpeakerStyle.symbol(for: self) }

    var tint: Color { SpeakerStyle.tint(for: self) }
}

extension Speaker {

    var tint: Color { SpeakerStyle.tint(for: self) }
}

extension TranscriptLanguage {

    /// Hues far enough apart to be told apart at badge size, and distinct from
    /// `AudioSource.tint` so a language badge is never mistaken for a source.
    var tint: Color {
        switch self {
        case .english: Palette.ink
        case .urdu: Palette.ink
        case .hindi: Palette.ink
        case .hindustani: Palette.ink
        }
    }
}

// MARK: - Formatting

enum Format {

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Recording headroom, phrased the way the user thinks about it.
    static func hours(_ hours: Double) -> String {
        guard hours.isFinite, hours > 0 else { return "no room left" }
        if hours < 1 { return "\(Int((hours * 60).rounded())) min" }
        return String(format: "%.1f h", hours)
    }

    static func channels(_ count: Int) -> String {
        switch count {
        case 1: "mono"
        case 2: "stereo"
        default: "\(count) ch"
        }
    }

    /// `segmentCount` greater than one is the visible proof that rolling
    /// segments were stitched back together, so it is spelled out.
    static func segments(_ count: Int) -> String {
        count == 1 ? "1 segment" : "\(count) segments joined"
    }
}
