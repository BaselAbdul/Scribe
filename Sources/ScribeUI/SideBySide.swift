import SwiftUI

/// Beside each other when they fit, and under each other when they do not.
///
/// `ViewThatFits` does this too, but it makes everything twice, and is asked for its size again
/// by every level above it. In a long meeting that was half of the time it took to open the
/// page. This asks each thing once and remembers what it said.
public struct SideBySide: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    public init(spacing: CGFloat = Space.medium, lineSpacing: CGFloat = 4) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    public static func fits(_ widths: [CGFloat], spacing: CGFloat, in width: CGFloat?) -> Bool {
        guard let width else { return true }
        return widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1)) <= width + 0.5
    }

    public func makeCache(subviews: Subviews) -> [CGSize] { subviews.map { $0.sizeThatFits(.unspecified) } }

    private func isRow(_ ideal: [CGSize], in width: CGFloat?) -> Bool { Self.fits(ideal.map(\.width), spacing: spacing, in: width) }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache ideal: inout [CGSize]) -> CGSize {
        let between = CGFloat(max(0, ideal.count - 1))
        if isRow(ideal, in: proposal.width) { return CGSize(width: ideal.reduce(0) { $0 + $1.width } + spacing * between, height: ideal.map(\.height).max() ?? 0) }
        let lines = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return CGSize(width: lines.map(\.width).max() ?? 0, height: lines.reduce(0) { $0 + $1.height } + lineSpacing * between)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache ideal: inout [CGSize]) {
        if isRow(ideal, in: proposal.width) {
            var x = bounds.minX
            for (one, size) in zip(subviews, ideal) {
                one.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            return
        }
        var y = bounds.minY
        for one in subviews {
            let space = ProposedViewSize(width: proposal.width, height: nil)
            one.place(at: CGPoint(x: bounds.minX, y: y), proposal: space)
            y += one.sizeThatFits(space).height + lineSpacing
        }
    }
}
