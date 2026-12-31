import Foundation

/// A moment the user marked while it was happening.
///
/// The point of this is that the interesting thirty seconds of a ninety-minute
/// meeting are obvious while they are happening and unfindable afterwards. A
/// marker costs one keystroke at the time and saves scrubbing later.
///
/// **Media time, not wall clock.** Scribe distinguishes the two deliberately —
/// a recording that was paused for ten minutes has a media clock that does not
/// match the wall clock, and every other position in the app (transcript
/// segments, search hits, timeline spans) is on the media clock. A marker
/// stored against the wall clock would land in the wrong place in exactly the
/// recordings that are long enough for markers to matter.
///
/// **Written for the watch.** The wrist is the surface that makes this feature
/// worth having: marking a moment on a Mac means reaching for a keyboard in
/// front of the people you are meeting, and marking it on a watch is a tap
/// nobody sees. So `source` exists from the start, `id` is a UUID so markers
/// created on two devices can be merged without collision, and `createdAt` is
/// recorded so a marker that arrives late — which is what a watch delivering
/// over a flaky link will do — can still be placed correctly rather than
/// appended at the end.
public struct Marker: Sendable, Codable, Identifiable, Equatable, Hashable {

    public let id: UUID
    /// Position in the recording, on the media clock.
    public var mediaTime: TimeInterval
    /// When it was created, for ordering deliveries that arrive out of order.
    public var createdAt: Date
    /// Optional label. Unused by the Mac's hotkey, which exists precisely
    /// because typing during a meeting is the thing being avoided, but there
    /// for a considered marker added afterwards.
    public var note: String?
    public var source: Source

    public enum Source: String, Sendable, Codable, Equatable, CaseIterable {
        case mac
        case phone
        case watch

        public var displayName: String {
            switch self {
            case .mac: return "Mac"
            case .phone: return "iPhone"
            case .watch: return "Apple Watch"
            }
        }
    }

    public init(id: UUID = UUID(),
                mediaTime: TimeInterval,
                createdAt: Date = Date(),
                note: String? = nil,
                source: Source) {
        self.id = id
        self.mediaTime = max(0, mediaTime)
        self.createdAt = createdAt
        self.note = note?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.source = source
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Operations on a set of markers, kept here rather than on `Session` so the
/// same rules apply to markers arriving from a watch as to ones made on the Mac.
public enum Markers {

    /// Two markers closer together than this are taken to be the same moment.
    ///
    /// Needed because the obvious failure of a one-key marker is pressing it
    /// twice, and because a watch that retries a delivery will send the same
    /// moment again with a different id. Three seconds is long enough to cover
    /// both and short enough that two genuinely distinct marks a breath apart
    /// still both survive.
    public static let coalesceWindow: TimeInterval = 3

    /// Adds a marker unless it duplicates one already there.
    ///
    /// Returns whether it was added, so a caller can tell the user "marked" or
    /// "already marked" rather than silently doing nothing — an unacknowledged
    /// keystroke during a meeting gets pressed again.
    @discardableResult
    public static func insert(_ marker: Marker, into markers: inout [Marker]) -> Bool {
        if let existing = markers.first(where: {
            abs($0.mediaTime - marker.mediaTime) < coalesceWindow
        }) {
            // A later marker carrying a note is worth keeping over a bare one:
            // the note is the only part a duplicate can add.
            if existing.note == nil, let note = marker.note,
               let index = markers.firstIndex(of: existing) {
                markers[index].note = note
                return true
            }
            return false
        }
        markers.append(marker)
        markers.sort { $0.mediaTime < $1.mediaTime }
        return true
    }

    /// The marker nearest a position, within a tolerance — for "is this segment
    /// marked?" without demanding an exact time match.
    public static func marker(near mediaTime: TimeInterval,
                              in markers: [Marker],
                              tolerance: TimeInterval) -> Marker? {
        markers
            .filter { abs($0.mediaTime - mediaTime) <= tolerance }
            .min { abs($0.mediaTime - mediaTime) < abs($1.mediaTime - mediaTime) }
    }

    /// The next marker after a position, for stepping through them.
    public static func next(after mediaTime: TimeInterval, in markers: [Marker]) -> Marker? {
        markers.filter { $0.mediaTime > mediaTime + 0.001 }.min { $0.mediaTime < $1.mediaTime }
    }

    public static func previous(before mediaTime: TimeInterval, in markers: [Marker]) -> Marker? {
        markers.filter { $0.mediaTime < mediaTime - 0.001 }.max { $0.mediaTime < $1.mediaTime }
    }

    /// The transcript around each marker.
    ///
    /// This is what makes markers worth carrying into a ChatGPT hand-off: the
    /// user said "this bit matters" at the time, and the model gets to see
    /// which bits those were instead of a whole meeting flattened into one
    /// undifferentiated wall.
    public static func excerpts(for markers: [Marker],
                                in segments: [TranscriptSegment],
                                lead: TimeInterval = 20,
                                trail: TimeInterval = 20) -> [(marker: Marker, segments: [TranscriptSegment])] {
        markers.map { marker in
            let window = (marker.mediaTime - lead)...(marker.mediaTime + trail)
            return (marker, segments.filter { window.contains($0.startMediaTime) })
        }
    }

    /// The marked moments, written for a prompt.
    ///
    /// Returns `nil` rather than an empty section when there is nothing marked,
    /// so an unmarked recording produces no wording about markers at all — a
    /// prompt that says "highlighted moments: none" spends the model's
    /// attention saying nothing.
    public static func promptSection(for markers: [Marker],
                                     in segments: [TranscriptSegment]) -> String? {
        guard !markers.isEmpty, !segments.isEmpty else { return nil }
        let passages = excerpts(for: markers, in: segments)
            .filter { !$0.segments.isEmpty }
        guard !passages.isEmpty else { return nil }

        var lines = ["The person recording flagged these moments as important while the "
                     + "meeting was happening. Give them more weight than the rest of the "
                     + "transcript."]
        for (marker, segments) in passages {
            let stamp = timecode(marker.mediaTime)
            let text = segments.map(\.text).joined(separator: " ")
            if let note = marker.note {
                lines.append("[\(stamp)] (\(note)) \(text)")
            } else {
                lines.append("[\(stamp)] \(text)")
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func timecode(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total >= 3_600 {
            return String(format: "%d:%02d:%02d", total / 3_600, (total % 3_600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
