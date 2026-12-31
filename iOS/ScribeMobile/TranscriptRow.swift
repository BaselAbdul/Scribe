import ScribeCore
import ScribeUI
import SwiftUI

/// One transcript line, set in the script it is actually written in.
///
/// The typography is `ScribeUI`'s rather than this file's, so the phone and the
/// Mac resolve the same face and the same leading. Getting this wrong on one
/// platform and right on the other is a correctness bug, not a style
/// difference: Urdu cascaded to a Naskh face is about as readable to an Urdu
/// reader as English set in Fraktur.
struct TranscriptRow: View {

    let segment: TranscriptSegment
    /// Who this line is attributed to, decided for the whole transcript by
    /// `SpeakerAttribution` and passed down rather than guessed per row — a
    /// row cannot know whether the recording had two separable sides.
    var speaker: Speaker = .unattributed
    /// Whether the user marked this moment while it was happening.
    var isMarked: Bool = false

    private var script: TextScript { segment.script }

    var body: some View {
        VStack(alignment: script.isRightToLeft ? .trailing : .leading, spacing: 2) {
            Text(segment.text)
                .font(TranscriptTypography.font(for: script, size: 17))
                .lineSpacing(TranscriptTypography.lineSpacing(for: script, size: 17))
                // `.arabic` only. `TextScript.isRightToLeft` is defined as
                // exactly that, which matters because Devanagari is a
                // left-to-right script -- Hindi laid out right-to-left would be
                // as wrong as Urdu laid out left-to-right, and a naive "native
                // script means RTL" rule gets it backwards for half the
                // languages this app routes.
                .environment(\.layoutDirection, script.isRightToLeft ? .rightToLeft : .leftToRight)
                .multilineTextAlignment(script.isRightToLeft ? .trailing : .leading)
                .opacity(segment.isFinal ? 1 : 0.55)
                .frame(maxWidth: .infinity,
                       alignment: script.isRightToLeft ? .trailing : .leading)

            HStack(spacing: 6) {
                if isMarked {
                    Image(systemName: "bookmark.fill")
                        .foregroundStyle(Palette.ink)
                        .accessibilityLabel("You marked this moment")
                }
                Text(formatDuration(segment.startMediaTime))
                    .monospacedDigit()
                if speaker != .unattributed {
                    Label(speaker.displayName, systemImage: speaker.symbolName)
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(SpeakerStyle.tint(for: speaker))
                }
                if let language = segment.language {
                    Text(language.badgeLabel)
                }
                if segment.isLanguageAmbiguous {
                    Image(systemName: "questionmark.circle")
                        .accessibilityLabel("Urdu and Hindi were indistinguishable here")
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .listRowBackground(isMarked ? Palette.ink.opacity(0.12) : nil)
    }
}
