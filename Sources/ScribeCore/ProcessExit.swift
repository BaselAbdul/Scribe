import Darwin
import Foundation
import os

/// Counts native inference calls that are in flight, so the process can be
/// stopped without pulling state out from under one.
///
/// This exists for whisper.cpp, whose `whisper_*` entry points sit on top of
/// ggml's Metal backend and its graph scheduler. Neither is reentrant and
/// neither tolerates its backing device disappearing mid-call, so the process
/// has to be able to answer two questions on the way out: is anything inside
/// whisper right now, and can I stop anything new from getting in.
///
/// Deliberately a counter rather than a lock. The calls being tracked run on
/// several different serial queues — the language-ID queue and the
/// transcription queue are separate on purpose, because making a language
/// decision wait behind a 1.6 s `whisper_full` would give back the entire
/// latency `AcousticLanguageIdentifier` exists to remove — so the shutdown path
/// needs to observe all of them at once without serialising them against each
/// other.
public final class InferenceActivity: @unchecked Sendable {

    /// The one every `whisper_*` call site registers with.
    ///
    /// An instance type with a shared instance rather than a namespace of
    /// statics, so the tests can exercise the sealing rules on a gate of their
    /// own. Sealing the process-wide one to assert on it would refuse whisper
    /// to every other test in the run.
    public static let shared = InferenceActivity()

    public init() {}

    private let condition = NSCondition()
    private var inFlight = 0
    private var sealed = false
    private var hasCompletedACall = false

    /// Registers the start of a native call.
    ///
    /// Returns `false` once the process is leaving, and a caller that gets
    /// `false` **must not make the call**. That is the half of this that
    /// matters: waiting for in-flight work to drain is pointless if fresh work
    /// can still start behind the wait.
    public func begin() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !sealed else { return false }
        inFlight += 1
        return true
    }

    /// Registers the end of a call begun with `begin()`.
    public func end() {
        condition.lock()
        inFlight -= 1
        if inFlight <= 0 { condition.broadcast() }
        // ggml registers its Metal destructor the first time a device is
        // created, not when dyld loads the framework, so this is the earliest
        // moment an `atexit` handler is guaranteed to have been registered
        // after it — and therefore to run before it. See
        // `ProcessExit.interceptNormalExit`.
        let isFirst = !hasCompletedACall
        hasCompletedACall = true
        condition.unlock()

        if isFirst { ProcessExit.armInterceptIfRequested() }
    }

    /// Runs `body` with the call registered, or throws if the process is
    /// leaving.
    public func withRegistration<T>(_ body: () throws -> T) throws -> T {
        guard begin() else { throw InferenceSealed() }
        defer { end() }
        return try body()
    }

    /// Refuses all further calls and waits for the ones already running.
    ///
    /// Returns `true` if everything drained inside `timeout`. A `false` is not
    /// a failure the caller can do much about — it means some inference is
    /// still on the GPU — but it is worth logging, and `ProcessExit` leaves the
    /// process by a route that survives it either way.
    @discardableResult
    public func seal(waitingUpTo timeout: TimeInterval) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        sealed = true
        let deadline = Date().addingTimeInterval(timeout)
        while inFlight > 0 {
            guard condition.wait(until: deadline) else { return false }
        }
        return true
    }

    public var inFlightCount: Int {
        condition.lock()
        defer { condition.unlock() }
        return inFlight
    }

    /// Whether any native call has completed, and therefore whether ggml has
    /// had the chance to create a Metal device and register its destructor.
    public var hasRunNativeCode: Bool {
        condition.lock()
        defer { condition.unlock() }
        return hasCompletedACall
    }

    public var isSealed: Bool {
        condition.lock()
        defer { condition.unlock() }
        return sealed
    }


    /// Thrown by `withRegistration` when the process is leaving.
    public struct InferenceSealed: Error, CustomStringConvertible {
        public init() {}
        public var description: String { "the process is shutting down" }
    }
}

/// Leaves the process without running C++ static destructors.
///
/// `exit(3)` runs every destructor registered for a static object, and
/// whisper.framework registers one for ggml's process-global Metal device
/// registry. That destructor frees the Metal device, its command queues and its
/// resource sets while the rest of the process is still running, so any thread
/// inside whisper at that moment is left walking freed memory — which is
/// precisely the crash this type exists to prevent, seen three times in half an
/// hour as either a `SIGSEGV` at a wild address in
/// `ggml_backend_sched_backend_id_from_cur` or a `SIGABRT` from ggml's own
/// assertion in `ggml_metal_rsets_free`.
///
/// There is no ordering that makes running those destructors safe, because
/// whisper offers no way to ask the Metal backend to quiesce. So the process
/// does not run them: it drains what it can, then leaves through `_exit(2)`.
/// That is the same exit the kernel performs for `SIGKILL`, and it is safe for
/// exactly the reason `SIGKILL` is — nothing in user space is freed, so nothing
/// can be freed twice or freed early. GPU and Mach resources belong to the task
/// and the kernel reclaims them when the task dies.
///
/// What is given up is every other static destructor and `atexit` handler in
/// the process. Scribe's own external resources do not depend on them: Core
/// Audio taps and aggregate devices are destroyed through
/// `addTerminationHook`, which runs first, and Speech locale reservations are
/// released before the exit path is entered at all.
public enum ProcessExit {

    public typealias TerminationHook = @Sendable () -> Void

    private static let log = Logger(subsystem: "com.scribe.app", category: "ProcessExit")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hooks: [TerminationHook] = []
    nonisolated(unsafe) private static var leaving = false

    /// How long to let in-flight inference finish before leaving anyway.
    ///
    /// Not a correctness budget. Abandoning a graph mid-flight is safe here —
    /// that is the whole point of leaving through `_exit` — so this only buys
    /// tidiness, and it is sized to the one case where tidiness is free: a
    /// language-ID window, which is about 40 ms.
    ///
    /// Deliberately far below the 1.6 s a `whisper_full` on the large model
    /// takes, because waiting for one of those cannot pay. The transcript has
    /// already been finalised by `applicationShouldTerminate` before the quit
    /// gets here, so a correction still on the GPU is work whose result nothing
    /// will read. Measured at 0.5 s, quitting mid-transcription spent the full
    /// budget and abandoned the call anyway; this spends 150 ms to reach the
    /// same place, and still lets a language-ID window finish cleanly.
    public static let quiesceTimeout: TimeInterval = 0.15

    /// Registers work to run on the way out, before the process leaves.
    ///
    /// For resources that outlive the process and therefore genuinely leak:
    /// Core Audio objects living in `coreaudiod`, and anything else the kernel
    /// will not reclaim. Hooks run in the order they were added, on whichever
    /// thread is exiting, and must be quick and synchronous.
    public static func addTerminationHook(_ hook: @escaping TerminationHook) {
        lock.lock()
        defer { lock.unlock() }
        hooks.append(hook)
    }

    /// Runs the termination hooks, stops inference, and leaves.
    public static func now(_ status: Int32) -> Never {
        lock.lock()
        if leaving {
            lock.unlock()
            // Another call is already on its way out and will reach `_exit`
            // within milliseconds. Not returning is the whole contract here:
            // this thread must not carry on into code whose state is being
            // torn down. So it waits — but with a deadline, because the one
            // way this could deadlock is a termination hook that itself calls
            // `exit`, which would re-enter on the exiting thread and park the
            // only thread able to finish the job.
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
            _exit(status)
        }
        leaving = true
        let pending = hooks
        lock.unlock()

        for hook in pending { hook() }

        // Logged because it is the one part of this that costs the user time.
        // A quit that drains in single-digit milliseconds is the normal case
        // and a `drained=false` is worth seeing, since it means a graph was
        // abandoned on the GPU rather than allowed to finish.
        let started = Date()
        let inFlight = InferenceActivity.shared.inFlightCount
        let drained = InferenceActivity.shared.seal(waitingUpTo: quiesceTimeout)
        let elapsed = Date().timeIntervalSince(started)
        // `notice` rather than `info`: info-level messages are memory-backed
        // and evicted within minutes, which made this useless as evidence — a
        // run of twelve quits had three records left by the time it finished.
        // How the process left is exactly the thing you want to still be able
        // to read afterwards.
        log.notice("""
            exiting with status \(status, privacy: .public): \
            \(inFlight, privacy: .public) inference call(s) in flight, \
            drained=\(drained, privacy: .public) in \
            \(String(format: "%.1f", elapsed * 1000), privacy: .public) ms
            """)

        // `_exit` does not flush stdio, and the headless harnesses report
        // through it.
        fflush(nil)
        _exit(status)
    }

    /// Asks for `exit()` calls made by code this app does not own to be routed
    /// into `now(_:)`.
    ///
    /// A backstop, not the mechanism. The deterministic path for Cmd-Q is
    /// `applicationWillTerminate`, which runs *before* AppKit's own `exit(0)`
    /// and can simply take over. This covers whatever reaches `exit()` without
    /// passing through a delegate callback at all.
    ///
    /// `atexit` works here only because of a detail that is easy to get wrong,
    /// and that this originally did get wrong. Handlers run in reverse
    /// registration order, so ours has to be registered *after* ggml's — and
    /// ggml does not register at dyld load, it registers lazily the first time
    /// a Metal device is created. Installing at launch therefore put ours
    /// first in the list and last to run, which is to say never: measured at
    /// ten crashes out of ten. So this only records the request, and the arming
    /// waits until an inference has actually completed.
    ///
    /// **The status is assumed to be zero**, which is why this is opt-in rather
    /// than installed by default. It is correct for AppKit, whose termination
    /// is always a success, and wrong for anything that reports failure through
    /// its exit code — a test runner above all, which would have its failures
    /// turned into a pass. So the GUI app asks for this and nothing else does.
    public static func interceptNormalExit() {
        lock.lock()
        interceptRequested = true
        lock.unlock()

        // The request can arrive on either side of the first inference, and
        // both have to work. Arriving after it, there is nothing left to wait
        // for — ggml has registered, so arm immediately. Arriving before it,
        // `InferenceActivity.end` arms as soon as a call completes.
        if InferenceActivity.shared.hasRunNativeCode { armInterceptIfRequested() }
    }

    /// Installs the requested `atexit` handler, once ggml has certainly
    /// registered its own. Called by `InferenceActivity` after the first
    /// native call completes.
    static func armInterceptIfRequested() {
        lock.lock()
        guard interceptRequested, !interceptArmed else { lock.unlock(); return }
        interceptArmed = true
        lock.unlock()
        atexit { ProcessExit.now(0) }
    }

    nonisolated(unsafe) private static var interceptRequested = false
    nonisolated(unsafe) private static var interceptArmed = false
}
