import Foundation

/// Tracks the wall-clock and media-clock timelines separately.
///
/// These diverge the moment the user pauses: wall time keeps running, media
/// time does not. Transcript timestamps (added in a later milestone) are
/// offsets into the concatenated `.m4a`, i.e. *media* time, so mapping in both
/// directions has to survive an arbitrary number of pauses.
public struct RecordingTimeline: Sendable, Codable, Equatable {

    /// One contiguous stretch of actual recording, bounded by pauses.
    public struct Span: Sendable, Codable, Equatable {
        public let wallStart: Date
        public var wallEnd: Date?
        /// Media time at which this span begins in the final file.
        public let mediaStart: TimeInterval

        public func duration(now: Date) -> TimeInterval {
            (wallEnd ?? now).timeIntervalSince(wallStart)
        }
    }

    public private(set) var spans: [Span] = []
    public private(set) var startedAt: Date?

    public init() {}

    public var isRunning: Bool {
        spans.last.map { $0.wallEnd == nil } ?? false
    }

    public mutating func start(now: Date = Date()) {
        guard spans.isEmpty else { return }
        startedAt = now
        spans = [Span(wallStart: now, wallEnd: nil, mediaStart: 0)]
    }

    public mutating func pause(now: Date = Date()) {
        guard !spans.isEmpty, spans[spans.count - 1].wallEnd == nil else { return }
        spans[spans.count - 1].wallEnd = now
    }

    public mutating func resume(now: Date = Date()) {
        guard let last = spans.last, last.wallEnd != nil else { return }
        let mediaSoFar = mediaElapsed(now: now)
        spans.append(Span(wallStart: now, wallEnd: nil, mediaStart: mediaSoFar))
    }

    public mutating func stop(now: Date = Date()) {
        pause(now: now)
    }

    /// Time since the very first start, *including* time spent paused.
    public func wallElapsed(now: Date = Date()) -> TimeInterval {
        guard let startedAt else { return 0 }
        let end = isRunning ? now : (spans.last?.wallEnd ?? now)
        return end.timeIntervalSince(startedAt)
    }

    /// Duration of recorded audio, *excluding* time spent paused. This is the
    /// length the finished file should have.
    public func mediaElapsed(now: Date = Date()) -> TimeInterval {
        spans.reduce(0) { $0 + $1.duration(now: now) }
    }

    public func totalPausedDuration(now: Date = Date()) -> TimeInterval {
        max(0, wallElapsed(now: now) - mediaElapsed(now: now))
    }

    /// Media-time offset for a moment of wall-clock time, or `nil` if that
    /// moment fell inside a pause and so was never recorded.
    public func mediaTime(forWall wallDate: Date, now: Date = Date()) -> TimeInterval? {
        for span in spans {
            let end = span.wallEnd ?? now
            if wallDate >= span.wallStart && wallDate <= end {
                return span.mediaStart + wallDate.timeIntervalSince(span.wallStart)
            }
        }
        return nil
    }

    /// Wall-clock moment that a media-time offset corresponds to. This is what
    /// turns a future transcript timestamp back into "when was this said".
    public func wallDate(forMedia mediaTime: TimeInterval, now: Date = Date()) -> Date? {
        for span in spans {
            let duration = span.duration(now: now)
            if mediaTime >= span.mediaStart && mediaTime <= span.mediaStart + duration {
                return span.wallStart.addingTimeInterval(mediaTime - span.mediaStart)
            }
        }
        return nil
    }
}

/// Formats a duration as `H:MM:SS` (hours dropped when zero).
public func formatDuration(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                 : String(format: "%d:%02d", m, s)
}
