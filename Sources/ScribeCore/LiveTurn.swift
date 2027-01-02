import Foundation

/// Which side was sounding, for every tenth of a second of a recording.
///
/// The words of a meeting are heard in the mix of both sides, and so they come without a speaker.
/// But which track was loud while they were said is known, and that is all it takes to say "You"
/// or "Others" at once. Telling the others apart needs their voices, and comes afterwards.
public struct WhoSpoke: Sendable {
    public static let step = 0.1
    private var you: [Float] = [], others: [Float] = []

    public init() {}

    /// - Parameter you: how loud the microphone was, with the call already taken out of it.
    public mutating func add(you: Float, others: Float) { self.you.append(you); self.others.append(others) }

    /// Who said each of these, or `.unattributed` when it was both, neither or cannot be known.
    public func speakers(_ spans: [(start: TimeInterval, end: TimeInterval)]) -> [Speaker] {
        // In a room there is no call, and the microphone hears everybody.
        guard let loudest = others.max(), loudest > 0.002 else { return spans.map { _ in .unattributed } }
        let yours = Self.bar(you), theirs = Self.bar(others)
        return spans.map { span in
            let from = max(0, Int(span.start / Self.step)), to = min(you.count, max(from + 1, Int((span.end / Self.step).rounded(.up))))
            guard from < to else { return .unattributed }
            let a = you[from..<to].reduce(0) { $0 + ($1 > yours ? 1 : 0) }, b = others[from..<to].reduce(0) { $0 + ($1 > theirs ? 1 : 0) }
            if a > 0, a >= 2 * b { return .you }
            if b > 0, b >= 2 * a { return .others }
            return .unattributed
        }
    }

    /// Louder than this is somebody speaking and not the room.
    private static func bar(_ levels: [Float]) -> Float {
        let recent = levels.suffix(3_000).filter { $0 > 0 }.sorted()
        guard !recent.isEmpty else { return .greatestFiniteMagnitude }
        return max(0.003, min(0.02, recent[recent.count / 5] * 4))
    }
}

/// What one side said without a break, as one paragraph.
public struct LiveTurn: Sendable, Identifiable, Equatable {
    public var speaker: Speaker
    public var segments: [TranscriptSegment]

    /// The first line's, so that a paragraph keeps its place while it grows.
    public var id: UUID { segments[0].id }
    public var start: TimeInterval { segments[0].startMediaTime }
    public var end: TimeInterval { segments[segments.count - 1].endMediaTime }
    public var script: TextScript { TextScript.classify(segments[0].text) }
    public var text: String { Self.joined(segments) }
    public var settled: String { Self.joined(segments.filter(\.isFinal)) }
    /// The recogniser's guess at a sentence that is still being spoken.
    public var unsettled: String { Self.joined(segments.filter { !$0.isFinal }) }

    private static func joined(_ segments: [TranscriptSegment]) -> String {
        segments.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static let pause = 3.0
    private static let longEnough = 420

    /// - Parameter speakers: one for each segment.
    public static func make(_ segments: [TranscriptSegment], speakers: [Speaker]) -> [LiveTurn] {
        var turns: [LiveTurn] = [], length = 0
        for (segment, speaker) in zip(segments, speakers) where !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let last = turns.last, last.speaker == speaker, segment.startMediaTime - last.end < pause, length < longEnough,
               TextScript.classify(segment.text).isRightToLeft == last.script.isRightToLeft, (TextScript.classify(segment.text) == .devanagari) == (last.script == .devanagari) {
                turns[turns.count - 1].segments.append(segment)
                length += segment.text.count
            } else {
                turns.append(LiveTurn(speaker: speaker, segments: [segment]))
                length = segment.text.count
            }
        }
        return turns
    }
}
