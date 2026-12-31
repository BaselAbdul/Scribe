import Darwin
import Foundation
import ScribeCore
import os

/// Releases process-external resources when the app is killed rather than quit.
///
/// Two of the things Scribe holds do not belong to this process and therefore
/// survive it:
///
/// * **Core Audio taps and aggregate devices** live in `coreaudiod`.
/// * **Speech locale reservations** are a machine-wide resource capped at five
///   and were measured leaking across process boundaries — a spike that exited
///   without releasing left `mul_IN` held into the *next* process.
///
/// `applicationShouldTerminate` and `applicationWillTerminate` cover Cmd-Q and
/// a normal `kill`. They do not run for `SIGINT`, `SIGTERM` or `SIGHUP`, which
/// is how a script, a terminal window closing, or `pkill` ends the app — and
/// `pkill` is exactly what the verification suites use between runs. This
/// installs handlers for those.
///
/// Signals are handled with `DispatchSourceSignal`, not `signal(2)` handlers.
/// A real signal handler may only call async-signal-safe functions, and
/// destroying an aggregate device involves Mach IPC, allocation and locks —
/// none of which are safe in signal context. A dispatch source instead
/// receives the signal on a normal queue where all of that is fine, which is
/// why the default disposition has to be set to `SIG_IGN` first: otherwise the
/// kernel's default action kills the process before the queue ever runs.
///
/// `SIGKILL` cannot be caught by anything, by design. For that case the
/// verification relies on `coreaudiod` reaping objects whose owning process is
/// gone, which `Scripts/verify-teardown.sh` measures rather than assumes.
public enum ProcessTeardown {

    private static let log = Logger(subsystem: "com.scribe.app", category: "ProcessTeardown")

    /// Held for the process lifetime; a cancelled or deallocated
    /// `DispatchSourceSignal` stops delivering.
    nonisolated(unsafe) private static var sources: [DispatchSourceSignal] = []
    private static let installed = OSAllocatedUnfairLock(initialState: false)

    /// Extra work to run on an abnormal exit, e.g. releasing Speech locale
    /// reservations. Runs with a hard timeout, because a wedged async call
    /// must not stop the audio objects from being destroyed.
    public typealias AsyncCleanup = @Sendable () async -> Void

    /// Installs the handlers. Safe to call more than once; only the first call
    /// does anything.
    public static func install(timeout: TimeInterval = 3,
                               cleanup: AsyncCleanup? = nil) {
        let alreadyInstalled = installed.withLock { state -> Bool in
            if state { return true }
            state = true
            return false
        }
        guard !alreadyInstalled else { return }

        let signals: [Int32] = [SIGINT, SIGTERM, SIGHUP]
        for number in signals {
            // Stop the kernel's default action, or the process dies before the
            // dispatch source is ever scheduled.
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler {
                run(reason: "signal \(number)", timeout: timeout, cleanup: cleanup)
                // Exit with the conventional 128+n so a caller can still tell
                // what happened, and through `ProcessExit` so ggml's static
                // destructors never run against inference that is still on the
                // GPU. `pkill` is how the verification suites end the app
                // between runs, so this path is taken often and was one of the
                // ways the crash was reached.
                ProcessExit.now(128 + number)
            }
            source.resume()
            sources.append(source)
        }

        // Covers `exit()` from anywhere else in the process, including the
        // control channel's `quit` command and AppKit's own `exit(0)` at the
        // end of `-[NSApplication terminate:]`.
        //
        // A termination hook rather than a bare `atexit`, because
        // `ProcessExit.now` leaves through `_exit` and so runs no `atexit`
        // handler registered before it. Everything that has to happen on the
        // way out has to be reachable from that one path, and this is how it
        // gets there.
        //
        // macOS only, because the only thing it does is destroy Core Audio
        // objects and iOS has none to destroy. The locale reservations are
        // deliberately not attempted here — this runs on the exiting thread
        // with the runtime winding down, which is no place to start a task and
        // wait on it.
        #if os(macOS)
        ProcessExit.addTerminationHook {
            _ = SystemAudioTap.destroyRegisteredObjects()
        }
        #endif

        log.info("abnormal-termination handlers installed for SIGINT, SIGTERM, SIGHUP")
    }

    /// Destroys the audio objects and runs `cleanup`, bounded by `timeout`.
    public static func run(reason: String,
                           timeout: TimeInterval = 3,
                           cleanup: AsyncCleanup? = nil) {
        // Audio objects first and unconditionally. They are the ones that are
        // both certain to leak and certain to be destroyable synchronously.
        //
        // On iOS there are none: taps and aggregate devices are HAL objects
        // that live in `coreaudiod`, and the phone has neither. The locale
        // reservations below are the whole of the iOS teardown, and they are
        // the half that genuinely leaks across processes.
        #if os(macOS)
        let destroyed = SystemAudioTap.destroyRegisteredObjects()
        log.info("teardown (\(reason)): destroyed \(destroyed) audio object(s)")
        #endif

        guard let cleanup else { return }
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            await cleanup()
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            log.error("teardown (\(reason)): async cleanup timed out after \(timeout)s")
        }
    }
}
