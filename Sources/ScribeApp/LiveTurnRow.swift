import AppKit
import ScribeCore
import ScribeUI
import SwiftUI

/// What one side said without a break, while the meeting is still running.
@MainActor
struct LiveTurnRow: View {
    var turn: LiveTurn
    var isMarked: Bool
    /// Writes these lines again, in the language the user says it was.
    var onOverride: (TranscriptLanguage) -> Void
    @State private var showsPreview = false

    private static var textSize: CGFloat { TextSize.points(15) }
    private var previews: String? {
        let lines = turn.segments.compactMap(\.romanizedText)
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: Space.small) {
                if turn.speaker != .unattributed {
                    Image(systemName: turn.speaker == .you ? "circle.fill" : "circle").font(.sized(8)).accessibilityHidden(true)
                    Text(turn.speaker.displayName).font(.sized(12, weight: .semibold))
                }
                Text(formatDuration(turn.start)).font(.sized(12)).monospacedDigit().foregroundStyle(Palette.quiet)
                if isMarked { Image(systemName: "bookmark.fill").font(.sized(10)).accessibilityLabel("Marked") }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            words
            if showsPreview, let previews { Text(previews).font(.sized(12)).foregroundStyle(Palette.quiet).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.vertical, 8)
        .contextMenu {
            Button("Copy") { copy(turn.text) }
            if previews != nil { Button(showsPreview ? "Hide the First Version" : "Show the First Version") { showsPreview.toggle() } }
            Divider()
            // Always there, because Scribe can be wrong without knowing it, and only the person
            // who was there can tell.
            Button("Write This in Urdu") { onOverride(.urdu) }
            Button("Write This in Hindi") { onOverride(.hindi) }
            Button("Write This in English") { onOverride(.english) }
        }
    }

    /// The direction is set on the words alone. The name and the time are read from left to
    /// right whatever was spoken. Both alignments stay at `.leading`, which in a line from right
    /// to left is the right edge.
    private var words: some View {
        // What is still being said may change, and so it does not look settled.
        (Text(turn.settled) + Text(turn.settled.isEmpty || turn.unsettled.isEmpty ? "" : " ") + Text(turn.unsettled).foregroundColor(Palette.quiet))
            .font(TranscriptTypography.font(for: turn.script, size: Self.textSize))
            .lineSpacing(TranscriptTypography.lineSpacing(for: turn.script, size: Self.textSize))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, turn.script.isRightToLeft ? .rightToLeft : .leftToRight)
            .textSelection(.enabled)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
