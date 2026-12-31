import Foundation

/// Picking and tracking a run that re-transcribes many recordings at once.
///
/// This exists because of a measured state of the library rather than a
/// feature request: on this machine 23 of 24 transcribed recordings contain
/// only the far side of the conversation, because a verification script left
/// `transcriptionSource` on `systemAudio`. The user's own voice was never
/// transcribed at all. That is invisible in the interface — a transcript with
/// 230 segments looks complete — and it is the corpus that full-text search
/// will index, so search would confidently answer "you never said that".
///
/// The pass is deliberately **from the mix, not from the two tracks
/// separately**, and the reasoning is worth keeping next to the code because
/// the other choice is superficially better:
///
/// * A mix pass is one run of the recogniser per recording. The separate-sides
///   pass is two, measured at 1.42× realtime on a 7:21 meeting — about ten
///   minutes each, so several hours across the library.
/// * A mix pass reads one audio file. On a library synced to iCloud where
///   every recording is an evicted placeholder, the separate-sides pass pulls
///   back twice as many bytes.
/// * Most importantly, the separate-sides pass produces a *worse* transcript on
///   any meeting recorded through speakers. Measured on this user's own
///   stand-up: the microphone heard the far end through the Mac's speakers, so
///   every utterance came back on both tracks and was labelled once as each
///   speaker. See `SpeakerAttribution.Crosstalk`.
///
/// So the bulk action recovers the missing half, which is the actual problem,
/// and speaker attribution stays a per-recording choice for meetings that were
/// recorded on headphones.
public enum BulkTranscription {

    /// Recordings whose saved transcript is demonstrably one side of a
    /// conversation, and which have a mixed track to recover the rest from.
    ///
    /// Ordered oldest first, so a run that is interrupted has worked through
    /// the recordings least likely to still be in the user's head.
    ///
    /// Note what is *not* here: recordings with no transcript at all. Those are
    /// a different action with a different cost — transcribing something for
    /// the first time is not repairing something that is wrong — and sweeping
    /// them into this run would turn a targeted repair into an open-ended job.
    public static func oneSidedCandidates(in sessions: [Session]) -> [Session] {
        sessions
            .filter { session in
                guard session.tracks.contains(where: { $0.source == .mixed }) else { return false }
                let attribution = SpeakerAttribution(session: session,
                                                     segments: session.transcript)
                if case .oneSideOnly = attribution.availability { return true }
                return false
            }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// Name for the sidecar that preserves a transcript about to be replaced.
    ///
    /// Kept as a file beside the session rather than as a new field on
    /// `Session`, for two reasons. The schema stays where it is, so a session
    /// written by this build still opens in an older one. And the archive is a
    /// complete `TranscriptExportDocument` rather than a bare array, so it can
    /// be read back by anything that reads an export — including by hand, in a
    /// text editor, which is the form that matters when someone wants to know
    /// what was there before.
    public static func archiveFileName(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return "transcript-superseded-\(formatter.string(from: date)).json"
    }

    /// True for a file this type wrote, so the archives can be found again
    /// without keeping an index of them.
    public static func isArchiveFileName(_ name: String) -> Bool {
        name.hasPrefix("transcript-superseded-") && name.hasSuffix(".json")
    }
}

/// How far a bulk run has got, in the terms the interface reports it.
///
/// A count rather than a fraction, and the current title rather than a bare
/// spinner, because this runs for long enough that the user has to be able to
/// decide whether to wait — and because this app has a history of failures
/// that were indistinguishable from progress.
public struct BulkTranscriptionProgress: Sendable, Equatable {
    public var total: Int
    /// Recordings whose new transcript is saved. Work already banked: a run
    /// stopped here loses nothing.
    public var completed: Int
    /// Recordings the recogniser could not get text out of. Counted rather
    /// than aborting the run, because one unreadable file should not strand
    /// the other twenty-two.
    public var failed: Int
    public var currentTitle: String?
    /// Set once the user has asked to stop. The recording in flight still
    /// finishes and is saved; stopping mid-inference would throw away minutes
    /// of work for no benefit.
    public var isStopping: Bool

    public init(total: Int,
                completed: Int = 0,
                failed: Int = 0,
                currentTitle: String? = nil,
                isStopping: Bool = false) {
        self.total = total
        self.completed = completed
        self.failed = failed
        self.currentTitle = currentTitle
        self.isStopping = isStopping
    }

    public var isFinished: Bool { completed + failed >= total }

    /// `"3 of 23"`.
    public var countSummary: String { "\(min(completed + failed + 1, total)) of \(total)" }

    /// The line under the heading in the banner.
    public var detail: String {
        if isStopping {
            return "Finishing the current recording, then stopping. "
                + "\(completed) of \(total) already saved."
        }
        var parts = [countSummary]
        if let currentTitle { parts.append("“\(currentTitle)”") }
        if failed > 0 { parts.append("\(failed) could not be read") }
        return parts.joined(separator: " · ")
    }

    /// What to say when the run ends, which has to distinguish "finished",
    /// "stopped early" and "finished but some failed" — they look identical
    /// from a progress bar that has gone away.
    public func completionMessage(wasStopped: Bool) -> String {
        var sentence: String
        if wasStopped {
            sentence = "Stopped after re-transcribing \(completed) of \(total) recording(s)."
        } else {
            sentence = "Re-transcribed \(completed) of \(total) recording(s)."
        }
        if failed > 0 {
            sentence += " \(failed) produced no text and were left as they were."
        }
        if completed > 0 {
            sentence += " The previous transcripts were kept alongside each recording."
        }
        return sentence
    }
}
