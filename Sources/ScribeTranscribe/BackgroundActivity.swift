import Foundation
import os
#if os(iOS)
import UIKit
#endif

/// Asks iOS not to suspend the app during a piece of work that has no other
/// protection.
///
/// Scope, stated plainly, because it is easy to over-claim: this buys the
/// system's discretionary grace period — historically around thirty seconds —
/// and nothing more. It is not a way to run for minutes in the background, and
/// it will not get a 574 MB download over the line on its own.
///
/// What it does buy is worth having anyway. A download interrupted at the
/// moment the user switches apps otherwise loses whatever was in the 4 MiB
/// write buffer and, worse, is killed between the last write and the size
/// check, so the `.partial` file's length and the store's idea of it diverge.
/// Holding the app awake long enough to flush and close means the next attempt
/// resumes from a known offset. The resume is what makes a dropped download
/// cheap; this makes the resume point trustworthy.
///
/// On macOS every member is a no-op. `ProcessInfo.beginActivity` is the Mac
/// equivalent and `RecordingEngine` already holds one for the recording
/// itself; a download does not need the machine kept awake.
final class BackgroundActivity: @unchecked Sendable {

    #if os(iOS)
    private let state = OSAllocatedUnfairLock<UIBackgroundTaskIdentifier>(initialState: .invalid)
    #endif

    /// - Parameter name: shown in the system's own diagnostics when a task is
    ///   killed for overrunning, which is the only place it is ever read.
    init(name: String) {
        #if os(iOS)
        let state = self.state
        // `beginBackgroundTask` is main-thread-only, and this is constructed
        // from an actor that is deliberately not the main one. Dispatching
        // rather than hopping keeps the caller synchronous; `end()` dispatches
        // to the same queue afterwards, so the two cannot land out of order.
        DispatchQueue.main.async {
            let identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
                // The expiration handler must end the task or the system kills
                // the process outright.
                let expiring = state.withLock { current -> UIBackgroundTaskIdentifier in
                    defer { current = .invalid }
                    return current
                }
                if expiring != .invalid { UIApplication.shared.endBackgroundTask(expiring) }
            }
            state.withLock { $0 = identifier }
        }
        #else
        _ = name
        #endif
    }

    /// Idempotent, and safe to call from any thread.
    func end() {
        #if os(iOS)
        let state = self.state
        DispatchQueue.main.async {
            let identifier = state.withLock { current -> UIBackgroundTaskIdentifier in
                defer { current = .invalid }
                return current
            }
            if identifier != .invalid { UIApplication.shared.endBackgroundTask(identifier) }
        }
        #endif
    }

    deinit { end() }
}
