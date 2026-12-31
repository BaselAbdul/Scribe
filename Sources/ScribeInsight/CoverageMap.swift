import Foundation
import ScribeCore

/// Accounts for every minute of a meeting.
///
/// This is how Scribe keeps the only promise it can keep. It cannot promise to
/// miss nothing. It can promise that whatever it might have missed is visible.
public enum CoverageMap {

    /// - Parameters:
    ///   - statuses: what became of each spoken line. A line that is absent was
    ///     never accounted for.
    ///   - speech: what the deep transcript did with each stretch of audio, or `nil`
    ///     for a recording that never had one.
    public static func build(duration: TimeInterval, lines: [EvidenceLine], statuses: [UUID: CoverageSpan.Status],
                             speech: [SpeechSpan]?) -> [CoverageSpan] {
        guard duration > 0 else { return [] }
        let spoken = lines.filter { $0.origin == .speech && $0.end > $0.start }
        let edges = Set(spoken.flatMap { [$0.start, $0.end] } + (speech ?? []).flatMap { [$0.start, $0.end] } + [0, duration])
            .filter { (0...duration).contains($0) }.sorted()
        let ordered = spoken.sorted { $0.start < $1.start }
        let longest = ordered.map { $0.end - $0.start }.max() ?? 0
        var first = 0
        var spans: [CoverageSpan] = []
        for (start, end) in zip(edges, edges.dropFirst()) {
            // Nothing that began this long ago can still be going on.
            while first < ordered.count, ordered[first].start < start - longest { first += 1 }
            let here = ordered[first...].prefix { $0.start < end }.filter { $0.end > start }
            let status = status(here.map { line in
                line.isUnclear ? .unclear : statuses[line.id] ?? .notAnalysed
            }, audio: speech.map { $0.first { $0.start < end && $0.end > start }?.kind }, length: end - start)
            if spans.last?.status == status { spans[spans.count - 1].end = end } else { spans.append(CoverageSpan(start: start, end: end, status: status)) }
        }
        return bridged(spans)
    }

    private static func status(_ here: [CoverageSpan.Status], audio: SpeechSpan.Kind??, length: TimeInterval) -> CoverageSpan.Status {
        // The worst news wins. Two people were talking and one was not understood.
        for status in [CoverageSpan.Status.unclear, .notAnalysed, .used, .smallTalk] where here.contains(status) { return status }
        switch audio {
        case .some(.some(.noSpeech)): return .noSpeech
        case .some(.some(.failed)): return .unclear
        case .some(.some(.speech)), .some(.none): return length > 1 ? .unclear : .noSpeech
        // No deep transcript, so a silence and speech nobody heard look the same.
        case .none: return length > 10 ? .notAnalysed : .noSpeech
        }
    }

    /// Breaths between lines take on what is around them, so that the map shows
    /// stretches of a meeting and not the gaps between its words.
    private static func bridged(_ spans: [CoverageSpan]) -> [CoverageSpan] {
        var out: [CoverageSpan] = []
        for (index, span) in spans.enumerated() {
            var span = span
            if span.status == .noSpeech, span.end - span.start < 3 {
                span.status = out.last?.status ?? (index + 1 < spans.count ? spans[index + 1].status : .noSpeech)
            }
            if out.last?.status == span.status { out[out.count - 1].end = span.end } else { out.append(span) }
        }
        return out
    }
}
