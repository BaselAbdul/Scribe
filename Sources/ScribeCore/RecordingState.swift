import Foundation

/// Lifecycle of a recording.
///
/// `paused` deliberately does not tear down the audio graph — the engine, tap
/// and aggregate device all stay alive so that resuming is instant and does not
/// glitch. Only file writing stops.
public enum RecordingState: String, Sendable, Codable, CaseIterable {
    case idle
    case recording
    case paused
    /// Finalising: flushing the last segment and concatenating.
    case stopping

    public var isActive: Bool {
        self == .recording || self == .paused
    }

    public var canStart: Bool { self == .idle }
    public var canPause: Bool { self == .recording }
    public var canResume: Bool { self == .paused }
    public var canStop: Bool { self == .recording || self == .paused }
}

/// Why a recording stopped, so the UI can explain itself.
public enum StopReason: Sendable, Equatable {
    case user
    case timerElapsed
    case diskCritical
    /// The conferencing app this recording was started for left the call, and
    /// stayed gone for longer than the grace period.
    ///
    /// Its own case rather than folded into `.user`, because "why did this
    /// recording end?" is a question people ask of a recording that ended
    /// sooner than they expected, and "you stopped it" would be a lie.
    case meetingEnded
    case failure(String)
}

/// Why a recording auto-paused without the user asking.
public enum AutoPauseReason: Sendable, Equatable {
    case diskCritical
}
