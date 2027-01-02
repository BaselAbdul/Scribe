import ScribeCore
import ScribeUI
import SwiftUI

/// A stretch of text that was on the screen, shown where it happened in the
/// transcript.
///
/// Visually distinct from speech and deliberately so. A slide is not an
/// utterance, and a row that looked like one would end up read as something
/// somebody said — which is the same mistake the prompt briefing exists to stop
/// a model making. Hence the monospaced text, the boxed background and the
/// source line: it reads as a quotation of a screen rather than of a person.
@MainActor
struct ScreenTextRow: View {

    let entry: ScreenTextEntry
    /// Collapsed by default past this many lines, because a shared document can
    /// recognise as forty lines and burying the conversation under it defeats the
    /// point of showing them together.
    private static let collapsedLineLimit = 6

    @State private var isExpanded = false

    private var lines: [String] { entry.lines }
    private var isTruncatable: Bool { lines.count > Self.collapsedLineLimit }
    private var visibleLines: [String] {
        isExpanded || !isTruncatable ? lines : Array(lines.prefix(Self.collapsedLineLimit))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "text.viewfinder")
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .padding(.top, 3)
                .accessibilityLabel("On the screen")

            VStack(alignment: .leading, spacing: 5) {
                header
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(visibleLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if isTruncatable {
                    Button(isExpanded
                           ? "Show less"
                           : "Show all \(lines.count) lines") {
                        gently(.easeOut(duration: 0.12)) { isExpanded.toggle() }
                    }
                    .buttonStyle(.link)
                    .font(.sized(.caption))
                }
                if entry.droppedLineCount > 0 {
                    // Said rather than hidden. A screenful of script the
                    // recogniser cannot read would otherwise look like a screen
                    // with less on it than there was.
                    Text(entry.droppedLineCount == 1
                         ? "1 line could not be read reliably and was left out."
                         : "\(entry.droppedLineCount) lines could not be read "
                           + "reliably and were left out.")
                        .font(.sized(.caption))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.07))
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 6) {
            Text(TranscriptExporter.mediaTimestamp(entry.mediaTime))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            Text("On screen")
                .font(.sized(.caption).weight(.medium))
                .foregroundStyle(.secondary)
            if let source = entry.appName {
                Text("· \(source)")
                    .font(.sized(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // Only worth saying when it was up long enough to mean something.
            if entry.duration >= 30 {
                Text("· shown for \(Self.duration(entry.duration))")
                    .font(.sized(.caption))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        guard minutes >= 1 else { return "\(Int(seconds))s" }
        return "\(minutes) min"
    }
}

/// Says that the screen is being read, and what is being read.
///
/// The in-app half of making a serious permission unmistakable. macOS already
/// puts its own indicator in the menu bar when anything captures the screen, and
/// this does not compete with it — it answers the question that indicator raises
/// but cannot: *what* is being captured. Naming the window is the difference
/// between a user who is reassured and one who goes looking.
@MainActor
struct ScreenTextIndicator: View {

    let target: String
    let entryCount: Int

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.viewfinder")
                .foregroundStyle(Palette.ink)
            Text("Reading text from \(target)")
                .lineLimit(1)
                .truncationMode(.middle)
            if entryCount > 0 {
                Text("· \(entryCount) captured")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.sized(.caption))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            Capsule().fill(Palette.ink.opacity(0.12))
        }
        .help("""
            Scribe is reading the text on \(target) so slides and shared documents \
            appear in the transcript. Nothing else on your screen is captured, no \
            screenshots are kept, and nothing leaves this Mac.
            """)
    }
}
