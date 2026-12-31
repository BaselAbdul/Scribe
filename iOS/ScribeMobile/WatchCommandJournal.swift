import Foundation
import UIKit
import os

/// A record of what the watch asked for and what happened.
///
/// This exists because the interesting failures are invisible from both ends.
/// On the wrist the user sees an outcome but not why; on the phone the app is
/// usually suspended in a pocket with nobody watching, and `os_log` on a device
/// cannot be streamed from a machine that only has `devicectl`. A file in the
/// app's container can be — `devicectl device copy from --domain-type
/// appDataContainer` — which makes "did a start from the watch actually capture
/// audio" a measurement instead of a question put to the user.
///
/// Two things are recorded that are not obvious and turn out to matter most:
/// how long after *process start* the command arrived, which is how a wake from
/// suspended is told apart from a command handled by an app that happened to
/// already be running; and the microphone buffer count before and after, which
/// is the only evidence that distinguishes a recording from a recorder that
/// says it is recording.
///
/// Under Library/Caches deliberately. `UIFileSharingEnabled` is on, so anything
/// in Documents appears in Files alongside the user's recordings, and a
/// diagnostics log is not a document.
enum WatchCommandJournal {

    /// Bounded, because this is a diagnostic and not an audit trail. Old lines
    /// are dropped rather than rotated: a second file to reason about would be
    /// more machinery than the problem deserves.
    private static let maximumLines = 400

    private static let queue = DispatchQueue(label: "com.scribe.mobile.watch-journal")
    private static let log = Logger(subsystem: "com.scribe.mobile", category: "WatchJournal")

    /// When this process began, as far as anything here can tell.
    ///
    /// Set on first touch, which is `PhoneWatchLink.start()` during launch. The
    /// gap between this and a command's arrival is the evidence for a background
    /// wake, so it has to be recorded before any message can be handled.
    private static let processStart = Date()

    static var url: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("watch-commands.log")
    }

    static func record(_ message: String) {
        // `processStart` is read before `Date()` deliberately. It is a lazy
        // `static let`, so the very first call is what initialises it, and
        // evaluating the two the other way round makes that first line report a
        // negative age — a rounding artefact in the one number this file exists
        // to measure.
        let start = processStart
        let now = Date()
        let sinceLaunch = now.timeIntervalSince(start)
        let stamp = ISO8601DateFormatter().string(from: now)
        let line = String(format: "%@  +%.2fs  %@", stamp, sinceLaunch, message)
        log.info("\(message, privacy: .public)")
        queue.async {
            guard let url else { return }
            var lines = (try? String(contentsOf: url, encoding: .utf8))?
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map(String.init) ?? []
            lines.append(line)
            if lines.count > maximumLines {
                lines.removeFirst(lines.count - maximumLines)
            }
            try? (lines.joined(separator: "\n") + "\n")
                .write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Describes the phase the app is in, in the words that matter here.
    ///
    /// `.background` on its own is ambiguous — it covers both an app that was
    /// running a moment ago and one the system has just resurrected — which is
    /// why `record` pairs it with the time since process start.
    static func phase() -> String {
        switch UIApplication.shared.applicationState {
        case .active: "foreground"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }
}
