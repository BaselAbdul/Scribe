import Foundation

/// A part of a meeting small enough to be read in one go.
public struct Chapter: Sendable, Equatable {
    public var lines: [EvidenceLine]
    public var tokens: Int
    public var start: TimeInterval { lines.first?.start ?? 0 }
    public var end: TimeInterval { lines.map(\.end).max() ?? 0 }

    public init(lines: [EvidenceLine], tokens: Int) {
        self.lines = lines
        self.tokens = tokens
    }
}

public enum TokenEstimate {
    /// About how much of a model's window some text takes, on the high side.
    ///
    /// High on purpose. When a prompt is too long the end of it is dropped without a
    /// word, so guessing low loses part of a meeting and guessing high costs seconds.
    public static func count(_ text: String) -> Int {
        var latin = 0, other = 0
        for scalar in text.unicodeScalars { if scalar.value < 0x250 { latin += 1 } else { other += 1 } }
        return Int((Double(latin) / 3 + Double(other) / 1.2).rounded(.up))
    }

    /// What each line costs beyond its words: its number, its time and its speaker.
    static let perLine = 14
}

/// Cuts a meeting into chapters at its pauses.
public enum ChapterSplitter {

    /// - Parameter overlap: seconds repeated at each join. Something said across a cut
    ///   would otherwise be half in one chapter and half in the next, and understood
    ///   in neither.
    public static func split(lines: [EvidenceLine], targetTokens: Int = 6_000, overlap: TimeInterval = 45) -> [Chapter] {
        let lines = lines.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        let costs = lines.map { TokenEstimate.count($0.text) + TokenEstimate.perLine }
        var chapters: [Chapter] = []
        var from = 0
        while from < lines.count {
            var total = 0, to = from
            while to < lines.count, to == from || total + costs[to] <= targetTokens {
                total += costs[to]
                to += 1
            }
            if to < lines.count, to - from > 1 { to = pause(from: from, to: to, costs: costs, lines: lines) }
            chapters.append(Chapter(lines: Array(lines[from..<to]), tokens: costs[from..<to].reduce(0, +)))
            guard to < lines.count else { break }
            // Step back for the overlap, but always further on than last time, and
            // never by more than a quarter, or a slow meeting would take for ever.
            var next = to
            while next - 1 > from, lines[to].start - lines[next - 1].start <= overlap,
                  costs[(next - 1)..<to].reduce(0, +) <= targetTokens / 4 { next -= 1 }
            from = overlap > 0 ? next : to
        }
        return chapters
    }

    /// The longest pause in the last fifth of what fits.
    private static func pause(from: Int, to: Int, costs: [Int], lines: [EvidenceLine]) -> Int {
        var spent = 0
        let limit = Double(costs[from..<to].reduce(0, +)) * 0.8
        var best = (cut: to, gap: lines[to].start - lines[to - 1].end)
        for index in from..<to {
            spent += costs[index]
            guard Double(spent) >= limit, index + 1 < to else { continue }
            let gap = lines[index + 1].start - lines[index].end
            if gap > best.gap { best = (index + 1, gap) }
        }
        return best.cut
    }
}
