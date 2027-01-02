import ScribeCore
import SwiftUI

/// Something one person said, or something that was on the screen.
///
/// Lines by one person run together under their name, so that a page reads as a
/// conversation and not as a log.
public struct TranscriptBlock: Identifiable {
    public var id: UUID
    public var person: SessionPerson?
    public var speaker: String
    public var start: TimeInterval
    public var lines: [TranscriptSegment]
    public var screen: ScreenTextEntry?

    public static func make(_ session: Session) -> [TranscriptBlock] {
        let segments = session.transcript.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let attribution = SpeakerAttribution(session: session, segments: segments)
        var blocks: [TranscriptBlock] = []
        for row in ScreenText.timeline(segments: segments, screenText: session.screenText ?? []) {
            switch row {
            case .screen(let entry):
                blocks.append(TranscriptBlock(id: entry.id, speaker: "On screen", start: entry.mediaTime, lines: [], screen: entry))
            case .speech(let line):
                let person = session.person(for: line), side = attribution.speaker(for: line)
                // Where it is not known, the time alone is more honest than a word for not knowing.
                let speaker = person?.displayName ?? (side == .unattributed ? "" : side.displayName)
                if let last = blocks.last, last.screen == nil, last.speaker == speaker, last.lines.count < 8,
                   line.startMediaTime - (last.lines.last?.endMediaTime ?? 0) < 20 {
                    blocks[blocks.count - 1].lines.append(line)
                } else {
                    blocks.append(TranscriptBlock(id: line.id, person: person, speaker: speaker, start: line.startMediaTime, lines: [line]))
                }
            }
        }
        return blocks
    }
}

/// A length as somebody would say it.
public func spokenLength(_ duration: TimeInterval) -> String {
    let minutes = Int((duration / 60).rounded())
    if minutes < 1 { return "under a minute" }
    if minutes < 60 { return minutes == 1 ? "1 minute" : "\(minutes) minutes" }
    let hours = minutes / 60, rest = minutes % 60
    return (hours == 1 ? "1 hour" : "\(hours) hours") + (rest == 0 ? "" : " \(rest) min")
}

/// Tells people apart without a hue: a small mark of their own beside the name.
public struct PersonMark: View {
    private static let all = ["circle", "diamond.fill", "circle.lefthalf.filled", "square", "triangle.fill", "circle.dotted", "square.fill", "diamond", "circle.bottomhalf.filled", "triangle"]
    var person: SessionPerson
    var size: CGFloat

    public init(_ person: SessionPerson, size: CGFloat = 8) {
        self.person = person
        self.size = size
    }

    public static func symbol(for person: SessionPerson) -> String {
        if person.isUser { return "circle.fill" }
        let number = Int(person.id.split(separator: "-").last ?? "") ?? person.id.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return all[max(0, number - 1) % all.count]
    }

    public var body: some View { Image(systemName: Self.symbol(for: person)).font(.system(size: size, weight: .bold)).foregroundStyle(Palette.ink).accessibilityHidden(true) }
}

/// Puts things in a row and starts another when it is full.
public struct FlowLayout: Layout {
    var spacing: CGFloat

    public init(spacing: CGFloat = 8) { self.spacing = spacing }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if let last = rows.last, last.width + spacing + size.width <= width {
                rows[rows.count - 1] = (last.items + [index], last.width + spacing + size.width, max(last.height, size.height))
            } else { rows.append(([index], size.width, size.height)) }
        }
        return rows
    }
}

