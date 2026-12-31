import Foundation
import OSLog
import ScribeCore

#if os(macOS)

/// Watches whether one conferencing app is still using the microphone, for as
/// long as a recording of it is running.
///
/// **Why this polls when `MeetingMonitor` refuses to.**
///
/// `MeetingMonitor` is event-driven and that is load-bearing: it runs all day,
/// idle, waiting for a meeting to start, and a timer firing four times a second
/// forever on a laptop is not something to add lightly. It gets away with it
/// because `kAudioDevicePropertyDeviceIsRunningSomewhere` on the input device
/// does deliver notifications, and "is anybody recording?" is exactly the
/// question it needs answered.
///
/// That property cannot answer this one. It is an OR across every process on
/// the device, and the moment Scribe starts recording, Scribe is one of them —
/// so the device reads `true` continuously from then on, and Chrome letting go
/// of the microphone changes nothing about it and fires nothing. The obvious
/// alternative, a listener on the conferencing process's own
/// `kAudioProcessPropertyIsRunningInput`, is the trap documented at the top of
/// `MeetingMonitor`: the HAL accepts the listener, reports the property exists,
/// returns the right value when read, and never once delivers a change.
///
/// So the only way to see a conferencing app let go while Scribe is recording
/// is to ask. What makes that acceptable here and not there is the scope: this
/// exists only while a recording started for a detected meeting is actually
/// running, it stops the moment that recording stops, and two seconds is a
/// tenth of the cadence the meeting monitor rejected. Enumerating the process
/// objects and reading two properties each costs well under a millisecond on
/// this machine — the spike in `Spikes/S4-Mute` does the same work at 5 Hz
/// alongside a running call without registering.
///
/// **What it deliberately does not decide.** This reports one fact — held, or
/// not held, and since when. Whether a release means the user muted or the call
/// ended is a question about *duration*, and it is answered by
/// `MeetingEnd.decide`. Those are the same signal read at two timescales, and
/// keeping the reading separate from the interpretation is what lets the
/// interpretation be unit-tested without a microphone.
@MainActor
public final class MeetingActivityWatcher {

    /// Called when the watched app takes or releases the microphone.
    public typealias ChangeHandler = @MainActor (Bool) -> Void

    private let log = Logger(subsystem: "com.scribe.audio", category: "meeting-activity")
    private var timer: DispatchSourceTimer?
    private var handler: ChangeHandler?
    private var app: MeetingApp?

    /// Whether the watched app is using the microphone right now.
    public private(set) var isHolding = true
    /// When it last let go, or `nil` while it is holding.
    public private(set) var releasedAt: Date?

    public private(set) var isWatching = false
    /// Polls performed, so a verification can prove this ran at all.
    public private(set) var pollCount = 0

    public init() {}

    /// Starts watching one app. Safe to call when already watching; the app
    /// being watched is replaced.
    public func start(watching app: MeetingApp,
                      interval: TimeInterval = 2,
                      onChange: @escaping ChangeHandler) {
        stop()
        self.app = app
        self.handler = onChange
        // Seeded as holding rather than as released. A recording that has just
        // started because an app opened the microphone is, by construction,
        // watching an app that has it — and seeding the other way would start
        // the grace clock at zero and could stop the recording two minutes into
        // a meeting that was going perfectly well.
        isHolding = true
        releasedAt = nil
        pollCount = 0
        isWatching = true

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.poll() }
        self.timer = timer
        timer.resume()
        log.notice("watching \(app.bundleIdentifier, privacy: .public) for the end of the call")
    }

    public func stop() {
        timer?.cancel()
        timer = nil
        handler = nil
        app = nil
        isWatching = false
        releasedAt = nil
        isHolding = true
    }

    deinit { timer?.cancel() }

    /// Reads the world once. Internal so a verification can step it.
    func poll() {
        guard let app else { return }
        pollCount += 1
        let holders = MeetingMonitor.processesUsingMicrophone()
        // Through the shared matcher, so this inherits the finding the whole
        // feature rests on: conferencing apps hold the microphone in child
        // processes, and on this machine the parent bundle identifier never
        // opens it at all. Matching on equality here would see Chrome release
        // the microphone the instant a call started.
        let held = holders.contains { MeetingDetection.match($0, in: [app]) != nil }
        guard held != isHolding else { return }
        isHolding = held
        releasedAt = held ? nil : Date()
        log.notice("""
            \(app.bundleIdentifier, privacy: .public) \
            \(held ? "took" : "released", privacy: .public) the microphone
            """)
        handler?(held)
    }
}

#else

/// The same shape, doing nothing, on iOS.
///
/// Not a stub awaiting an implementation: there is nothing to implement. This
/// is built on the Core Audio HAL's process objects, which are macOS-only, and
/// iOS does not publish what other apps are doing with the microphone to
/// anybody. The iOS counterpart to knowing a meeting has ended is the calendar,
/// which is a separate feature that does work there.
///
/// It exists so `RecordingEngine` is one type on both platforms rather than two
/// with a seam down the middle — the same reason `MeetingMonitor` has a stub.
@MainActor
public final class MeetingActivityWatcher {

    public typealias ChangeHandler = @MainActor (Bool) -> Void

    public private(set) var isHolding = true
    public private(set) var releasedAt: Date?
    public private(set) var isWatching = false
    public private(set) var pollCount = 0

    public init() {}

    public func start(watching app: MeetingApp,
                      interval: TimeInterval = 2,
                      onChange: @escaping ChangeHandler) {}

    public func stop() {}
}

#endif
