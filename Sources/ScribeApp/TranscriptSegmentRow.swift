import AppKit
import ScribeCore
import ScribeUI
import SwiftUI

// MARK: - Segment row

/// One transcribed utterance.
@MainActor
struct TranscriptSegmentRow: View {

    let segment: TranscriptSegment
    /// Who said it, as far as this recording can tell.
    ///
    /// Passed in rather than derived here because the answer is a property of
    /// the whole recording — a segment tagged `.microphone` means "you" in a
    /// call where the far side was captured separately and means nothing at
    /// all on a phone — and a row cannot see the recording.
    var speaker: Speaker = .unattributed
    /// The actual person, once voices have been told apart. Says more than
    /// `speaker` does, so it is shown instead.
    var person: SessionPerson?
    /// Re-transcribe this segment in a language the user picked. Taken as a
    /// closure rather than reached for through the environment so the row has
    /// no opinion about who owns the transcript.
    ///
    /// Absent where the transcript is being read rather than produced. A saved
    /// recording's segments are on disk and re-running the recogniser over one
    /// of them is a job for the Recordings list, so the menu drops those items
    /// instead of offering three buttons that would do nothing.
    var onOverride: ((TranscriptLanguage) -> Void)?

    @State private var showsRomanized = false

    private static let textSize: CGFloat = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            tags
            transcriptText
            if showsRomanized { provenance }
        }
        .padding(.vertical, 7)
        .contextMenu { menu }
    }

    // MARK: Text

    /// The one detail in this file that has to be right.
    ///
    /// `layoutDirection` is overridden on the text alone rather than on the
    /// whole row: the timestamp and the badges are Latin chrome that reads
    /// left-to-right whatever the speech was, and mirroring them would put the
    /// clock to the right of an Urdu line to no purpose.
    ///
    /// Both alignments below stay at `.leading`, which is the part that is
    /// easy to get backwards. `TextAlignment` and `Alignment` resolve against
    /// the layout direction, so inside a right-to-left environment `.trailing`
    /// is the *left* margin: pairing an RTL override with `.trailing`, as the
    /// obvious reading suggests, flushes Urdu against the wrong edge and rags
    /// it on the right. Rendering a wrapped Nastaliq paragraph offscreen and
    /// measuring where the ink lands confirms it — RTL with `.trailing` puts
    /// the short last line at x 1–95 of 300, RTL with `.leading` puts it at
    /// 273–299. Natural alignment plus the direction override is the pairing
    /// that works, and it is also the one that stays correct if the direction
    /// ever comes from the locale instead of from the segment.
    ///
    /// The frame sits inside the environment override for the same reason, so
    /// that a line too short to fill the width is pinned to the same margin
    /// the text is ragged from rather than to the ambient one.
    private var transcriptText: some View {
        Text(displayText)
            .underline(segment.certainty == .unclear, pattern: .dot, color: Palette.ink)
            .font(TranscriptTypography.font(for: segment.script, size: Self.textSize))
            .lineSpacing(TranscriptTypography.lineSpacing(for: segment.script,
                                                          size: Self.textSize))
            .multilineTextAlignment(.leading)
            // Nastaliq's line height is two and a half times the system
            // font's, and letting the row compress to a shorter estimate of it
            // clips the tails along the bottom edge.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, segment.isRightToLeft ? .rightToLeft : .leftToRight)
            .textSelection(.enabled)
            // Volatile text is the recogniser's current best guess at a
            // sentence still being spoken, so it reads as secondary: it will
            // be replaced, and it should not look settled.
            .foregroundStyle(segment.isFinal ? .primary : .secondary)
    }

    private var unclearHelp: String {
        let others = (segment.alternatives ?? []).map(\.text).filter { $0 != segment.text }
        guard !others.isEmpty else {
            return "Only one recogniser heard this, and not clearly. Play it back before relying on it."
        }
        return "The recognisers disagreed about this line. It could also be:\n\n"
            + others.prefix(3).map { "• " + $0 }.joined(separator: "\n")
    }

    private var displayText: String {
        segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Tags

    private var tags: some View {
        HStack(spacing: Space.small) {
            Circle().fill(tint).frame(width: 7, height: 7)
            Text(person?.displayName ?? (speaker == .unattributed ? segment.source.displayName : speaker.displayName)).font(.system(size: 12, weight: .semibold))
            Text(formatDuration(segment.startMediaTime)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.quiet)
            if segment.certainty == .unclear { Text("Not clear").font(.system(size: 12)).foregroundStyle(Palette.attention).help(unclearHelp) }
            if !segment.isFinal { Text("Still listening").font(.system(size: 12)).foregroundStyle(Palette.quiet) } else { nativeScriptPending }
            Spacer(minLength: 0)
        }
        .help(segment.language.map(provenanceSummary) ?? "")
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        if person != nil { return Palette.ink }
        return speaker == .unattributed ? segment.source.tint : speaker.tint
    }


    private func languageBadge(_ language: TranscriptLanguage) -> some View {
        Text(language.badgeLabel)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(language.tint.opacity(0.18), in: Capsule())
            .foregroundStyle(language.tint)
            .help(provenanceSummary(language))
    }

    /// Marked, not warned about. A coin flip between two registers of one
    /// spoken language is the honest state of affairs rather than a fault, so
    /// this is a quiet grey question mark and not an orange triangle.
    private var ambiguityMarker: some View {
        Image(systemName: "questionmark.circle")
            .font(.caption2)
            .foregroundStyle(Palette.quiet)
            .help("Urdu and Hindi are the same spoken language in different registers, "
                  + "so which one this is was a judgement call rather than a "
                  + "measurement. The words are the same either way; only the script "
                  + "differs, and you can set it yourself from this segment's context "
                  + "menu.")
    }

    @ViewBuilder
    private var nativeScriptPending: some View {
        if let language = segment.language, language.isHindustani {
            Label("\(language.script.displayName) pending",
                  systemImage: "clock.arrow.circlepath")
                .font(.caption2)
                .foregroundStyle(Palette.quiet)
                .help("This is Apple's romanized text. whisper.cpp is still producing "
                      + "the \(language.script.displayName) version, which will replace "
                      + "it here.")
        }
    }

    // MARK: Provenance

    /// A retroactive correction nobody can inspect is indistinguishable from
    /// the app inventing text, so whatever Apple originally produced stays one
    /// click away rather than being silently overwritten.
    @ViewBuilder
    private var provenance: some View {
        if let romanized = segment.romanizedText {
            VStack(alignment: .leading, spacing: 3) {
                Button {
                    showsRomanized.toggle()
                } label: {
                    Label(showsRomanized ? "Hide what Apple heard" : "What Apple heard",
                          systemImage: showsRomanized ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.quiet)

                if showsRomanized {
                    Text(romanized)
                        .font(.caption)
                        .foregroundStyle(Palette.quiet)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Apple's romanized text, replaced in place by whisper.cpp.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func provenanceSummary(_ language: TranscriptLanguage) -> String {
        var parts = [language.displayName]
        if let confidence = segment.confidence {
            parts.append("heard at \(Self.percent(confidence))")
        }
        if let languageConfidence = segment.languageConfidence {
            parts.append("language at \(Self.percent(languageConfidence))")
        }
        if let engine = segment.engineIdentifier {
            parts.append("via \(engine)")
        }
        if let face = TranscriptTypography.faceName(for: segment.script) {
            parts.append("set in \(face)")
        }
        return parts.joined(separator: " · ")
    }

    private static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    // MARK: Menu

    @ViewBuilder
    private var menu: some View {
        Button("Copy") { copy(displayText) }
        if segment.romanizedText != nil { Button(showsRomanized ? "Hide What Apple Heard" : "Show What Apple Heard") { showsRomanized.toggle() } }
        if let romanized = segment.romanizedText {
            Button("Copy Romanized Text") { copy(romanized) }
        }
        if let onOverride {
            Divider()
            // Offered on every segment rather than only the flagged ones. The
            // ambiguity flag marks where Scribe knows it guessed; it can also be
            // wrong without knowing, and the user is the one who can tell.
            Button("Transcribe as Urdu") { onOverride(.urdu) }
            Button("Transcribe as Hindi") { onOverride(.hindi) }
            Button("Transcribe as English") { onOverride(.english) }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
