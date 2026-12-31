import AVFoundation
import Foundation
import os
import ScribeCore

/// Finds and reassembles recordings that were interrupted rather than stopped.
///
/// Rolling segments exist for exactly this: an `.m4a` is only playable once its
/// container has been finalised on close, so a recording that dies with the
/// process leaves the *current* segment unreadable and every earlier one
/// intact. On a clean stop `SegmentedRecorder.finish` joins them; if the
/// process never got there, the segments are still sitting in the session
/// folder with no combined track beside them, and `session.json` — written
/// every state change by `persistCurrentSession` — has an empty track list.
///
/// So a power cut costs the user at most the final partial segment, and this
/// type is what hands back the rest. Segments are only deleted once a join has
/// succeeded, and the audio of a session that cannot be recovered is left
/// exactly as it was found — the one thing added to such a folder is a
/// `recovery-failed.json` note saying what was attempted and why it did not
/// work, which is what stops the app offering the same doomed recovery
/// forever. `discard(_:)` is the only call here that deletes audio, and only a
/// direct user choice reaches it.
public struct SessionRecovery: Sendable {

    /// A reassembly that ran to completion and produced nothing.
    ///
    /// Written into the session folder so it survives relaunch. Without it the
    /// scan re-offers the same unrecoverable recording on every launch and
    /// after every attempt, which is what made the Recover button look like it
    /// did nothing at all: it ran, failed, and the offer came straight back.
    public struct FailedAttempt: Codable, Sendable, Equatable {
        public var attemptedAt: Date
        /// Plain-language account of what was tried and why it produced no
        /// audio. Shown to the user verbatim, so it is written for them and
        /// not for a log reader.
        public var reason: String
        /// The inventory as it stood when the attempt ran, so the banner can
        /// say what is still on disk without re-walking the folder.
        public var segmentCount: Int
        public var byteCount: Int64

        public init(attemptedAt: Date, reason: String, segmentCount: Int, byteCount: Int64) {
            self.attemptedAt = attemptedAt
            self.reason = reason
            self.segmentCount = segmentCount
            self.byteCount = byteCount
        }
    }

    /// Marker file naming the failed attempt, kept beside the audio it
    /// describes. Deliberately not a preference: the record belongs with the
    /// files, so moving or deleting the folder takes it along.
    public static let failureMarkerName = "recovery-failed.json"

    /// One recording that needs reassembling.
    public struct Orphan: Sendable, Identifiable, Equatable {
        public var id: UUID { sessionID }
        public var sessionID: UUID
        public var directory: URL
        /// Session metadata, when it survived. A crash before the first save
        /// leaves segments with no `session.json` at all.
        public var title: String
        public var createdAt: Date
        /// Per source, the segment files found with no combined track.
        public var segmentsBySource: [AudioSource: [URL]]
        public var byteCount: Int64
        /// Set when a previous reassembly already tried and failed. Such a
        /// session is reported rather than offered.
        public var failure: FailedAttempt?

        public var segmentCount: Int { segmentsBySource.values.reduce(0) { $0 + $1.count } }
        public var sources: [AudioSource] {
            AudioSource.allCases.filter { segmentsBySource[$0]?.isEmpty == false }
        }

        /// Rough lower bound on what is recoverable, from the byte count at
        /// the configured bit rate. Shown to the user before they commit to a
        /// reassembly, because "3 files" means nothing and "about 12 minutes"
        /// does. Deliberately an estimate: reading the real duration means
        /// opening every segment, which is the expensive part of recovery.
        public func estimatedDuration(bitRatePerSource: Int = 64_000) -> TimeInterval {
            let sourceCount = max(1, sources.count)
            let bytesPerSecond = Double(bitRatePerSource / 8 * sourceCount)
            guard bytesPerSecond > 0 else { return 0 }
            return Double(byteCount) / bytesPerSecond
        }
    }

    /// What a reassembly achieved.
    public struct Outcome: Sendable {
        public var sessionID: UUID
        public var session: Session?
        public var tracks: [Session.Track]
        /// Segments that had been written but could not be read — after a
        /// crash, normally the single segment that was open at the time.
        public var lostSegments: [URL]
        /// The subset of `lostSegments` whose container was never finalised at
        /// all, as opposed to being indexed but missing its samples.
        public var unfinalisedSegments: [URL] = []
        public var failures: [String]
        /// How many segments were offered to the join across every source.
        public var offeredSegments: Int = 0
        /// Set when the attempt produced no audio: the account written into the
        /// session folder and shown to the user.
        public var failureRecord: FailedAttempt?

        public var recoveredDuration: TimeInterval {
            tracks.first { $0.source == .mixed }?.duration ?? tracks.first?.duration ?? 0
        }
        public var didRecoverAudio: Bool { !tracks.isEmpty }

        /// True when some audio came back but some segments did not, which is
        /// the case the user has to be told about explicitly.
        public var isPartial: Bool { didRecoverAudio && !lostSegments.isEmpty }
    }

    private let log = Logger(subsystem: "com.scribe.app", category: "SessionRecovery")
    public let store: SessionStore

    public init(store: SessionStore = SessionStore()) {
        self.store = store
    }

    // MARK: - Scanning

    /// Interrupted recordings on disk, split by whether recovery is still
    /// worth offering.
    public struct Scan: Sendable {
        /// Never attempted, so the Recover button is honest about them.
        public var offerable: [Orphan]
        /// Attempted and produced no audio. Reported with the reason instead
        /// of being offered again.
        public var unrecoverable: [Orphan]

        public var isEmpty: Bool { offerable.isEmpty && unrecoverable.isEmpty }
    }

    /// Every session folder holding segments that were never joined, sorted
    /// into what can still be tried and what has already been tried.
    ///
    /// Ordered oldest first, so recovering several after a crash presents them
    /// in the order they were recorded.
    public func scan() -> Scan {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: store.root,
                                                        includingPropertiesForKeys: nil) else {
            return Scan(offerable: [], unrecoverable: [])
        }

        var orphans: [Orphan] = []
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            guard let orphan = inspect(id: id, directory: entry) else { continue }
            orphans.append(orphan)
        }
        orphans.sort { $0.createdAt < $1.createdAt }
        return Scan(offerable: orphans.filter { $0.failure == nil },
                    unrecoverable: orphans.filter { $0.failure != nil })
    }

    /// Session folders whose segments were never joined and whose recovery has
    /// not already been tried and failed.
    public func findOrphans() -> [Orphan] { scan().offerable }

    /// Non-nil when this folder has unjoined segments.
    public func inspect(id: UUID, directory: URL) -> Orphan? {
        let fm = FileManager.default
        var segmentsBySource: [AudioSource: [URL]] = [:]
        var bytes: Int64 = 0

        for source in AudioSource.allCases {
            // A combined track already sitting there means this source was
            // joined; leftover segments are then just
            // `keepSegmentsAfterConcat` and must not be touched.
            let combined = directory.appendingPathComponent("\(source.rawValue).m4a")
            guard !fm.fileExists(atPath: combined.path) else { continue }

            let segments = AudioConcatenator.usableSegments(
                AudioConcatenator.segmentURLs(in: directory, source: source))
            guard !segments.isEmpty else { continue }
            segmentsBySource[source] = segments
            bytes += segments.reduce(0) { $0 + AudioConcatenator.fileSize($1) }
        }

        guard !segmentsBySource.isEmpty else { return nil }

        // Metadata if it survived, sensible stand-ins if it did not.
        let saved = try? store.load(id: id)
        let createdAt = saved?.createdAt
            ?? (try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate)
            ?? Date()

        return Orphan(sessionID: id,
                      directory: directory,
                      title: saved?.title ?? Session.defaultTitle(for: createdAt),
                      createdAt: createdAt,
                      segmentsBySource: segmentsBySource,
                      byteCount: bytes,
                      failure: loadFailure(in: directory))
    }

    // MARK: - The record of a failed attempt

    private func failureMarkerURL(in directory: URL) -> URL {
        directory.appendingPathComponent(Self.failureMarkerName)
    }

    /// The recorded failure for a session folder, if one was written.
    public func loadFailure(in directory: URL) -> FailedAttempt? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: failureMarkerURL(in: directory)) else { return nil }
        return try? decoder.decode(FailedAttempt.self, from: data)
    }

    /// Records that recovery was tried and produced nothing, so the offer
    /// stops coming back.
    ///
    /// Writing this is not destructive and is not a decision about the audio:
    /// the segments stay exactly where they are, and clearing the marker makes
    /// the session offerable again.
    @discardableResult
    public func recordFailure(_ attempt: FailedAttempt, in directory: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(attempt).write(to: failureMarkerURL(in: directory), options: .atomic)
            return true
        } catch {
            // A marker that cannot be written means the offer will come back
            // next launch. Worth saying so rather than pretending otherwise.
            log.error("""
                could not record the failed recovery attempt for \
                \(directory.lastPathComponent): \(error.localizedDescription)
                """)
            return false
        }
    }

    /// Forgets a recorded failure, putting the session back in the offer.
    public func clearFailure(in directory: URL) {
        try? FileManager.default.removeItem(at: failureMarkerURL(in: directory))
    }

    /// Stops offering a recording the user has chosen to leave alone, keeping
    /// every file.
    @discardableResult
    public func keepWithoutRecovering(_ orphan: Orphan, at date: Date = Date()) -> Bool {
        recordFailure(FailedAttempt(
            attemptedAt: date,
            reason: "You chose to keep this recording's segments without reassembling them.",
            segmentCount: orphan.segmentCount,
            byteCount: orphan.byteCount), in: orphan.directory)
    }

    /// Gets rid of an unrecoverable recording's folder.
    ///
    /// The only path in this type that removes audio, and it exists solely so
    /// the user has a way to say yes to that. Never called on their behalf.
    ///
    /// To the Trash rather than unlinked, where the platform has one. The audio
    /// here is unreadable but it is still the only copy of something that
    /// happened, "unrecoverable" is this code's opinion rather than a fact
    /// about the file, and a confirmation sheet is one stray click away from
    /// being accepted. The Trash makes that click survivable; `removeItem`
    /// does not.
    /// Returns where the folder went, when the platform can say.
    @discardableResult
    public func discard(_ orphan: Orphan) throws -> URL? {
        #if os(macOS)
        var trashed: NSURL?
        try FileManager.default.trashItem(at: orphan.directory, resultingItemURL: &trashed)
        log.info("""
            trashed unrecoverable session \(orphan.sessionID.uuidString, privacy: .public) \
            at the user's request
            """)
        return trashed as URL?
        #else
        // iOS has no user-visible Trash to move it to.
        try FileManager.default.removeItem(at: orphan.directory)
        log.info("""
            deleted unrecoverable session \(orphan.sessionID.uuidString, privacy: .public) \
            at the user's request
            """)
        return nil
        #endif
    }

    // MARK: - Reassembly

    /// Joins one orphan's segments and writes the repaired `session.json`.
    ///
    /// `keepSegments` mirrors the setting used on a normal stop. Segments are
    /// removed only for sources that joined successfully, so a partial failure
    /// still leaves the unrecovered audio on disk.
    public func reassemble(_ orphan: Orphan, keepSegments: Bool = false) async -> Outcome {
        var outcome = Outcome(sessionID: orphan.sessionID,
                              session: nil,
                              tracks: [],
                              lostSegments: [],
                              failures: [])

        // Mixed first so it becomes the primary track the UI plays.
        for source in [AudioSource.mixed, .microphone, .systemAudio] {
            guard let segments = orphan.segmentsBySource[source], !segments.isEmpty else { continue }
            let target = orphan.directory.appendingPathComponent("\(source.rawValue).m4a")
            let report = await AudioConcatenator.join(segments, into: target)
            outcome.lostSegments += report.unreadable
            outcome.unfinalisedSegments += report.unfinalised
            outcome.offeredSegments += report.offered

            guard let url = report.url else {
                outcome.failures.append("\(source.displayName): \(report.result.errorMessage ?? "unknown")")
                continue
            }

            // Read the format back off the joined file rather than assuming
            // the recorder's defaults: a session recovered from an older build
            // may not have been recorded at today's settings.
            let asset = AVURLAsset(url: url)
            var sampleRate = AudioFormats.sampleRate
            var channels = source == .microphone ? 1 : 2
            if let track = try? await asset.loadTracks(withMediaType: .audio).first,
               let descriptions = try? await track.load(.formatDescriptions),
               let description = descriptions.first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description) {
                sampleRate = asbd.pointee.mSampleRate
                channels = Int(asbd.pointee.mChannelsPerFrame)
            }

            outcome.tracks.append(Session.Track(source: source,
                                                fileName: url.lastPathComponent,
                                                duration: report.duration,
                                                sampleRate: sampleRate,
                                                channelCount: channels,
                                                byteCount: AudioConcatenator.fileSize(url),
                                                segmentCount: report.inserted))

            if !keepSegments {
                for segment in segments where !report.unreadable.contains(segment) {
                    try? FileManager.default.removeItem(at: segment)
                }
            }
        }

        guard !outcome.tracks.isEmpty else {
            // Nothing came back. Record why, beside the audio, so the offer
            // stops repeating and the user gets an account instead of a
            // button that appears to do nothing.
            let attempt = FailedAttempt(attemptedAt: Date(),
                                        reason: explainNoAudio(orphan, outcome),
                                        segmentCount: orphan.segmentCount,
                                        byteCount: orphan.byteCount)
            outcome.failureRecord = attempt
            log.error("""
                recovery produced no audio for \(orphan.sessionID.uuidString, privacy: .public): \
                \(attempt.reason, privacy: .public)
                """)
            if !recordFailure(attempt, in: orphan.directory) {
                outcome.failures.append(
                    "could not record this failed attempt, so it will be offered again")
            }
            return outcome
        }

        // An earlier failure that has now been overtaken by a successful
        // reassembly must not keep the session flagged.
        clearFailure(in: orphan.directory)

        // Repair the metadata. A session that was never saved is rebuilt from
        // what the audio itself says.
        var session = (try? store.load(id: orphan.sessionID))
            ?? Session(id: orphan.sessionID, title: orphan.title, createdAt: orphan.createdAt)
        session.tracks = outcome.tracks
        if let mixed = outcome.tracks.first(where: { $0.source == .mixed }), mixed.duration > 0 {
            session.duration = mixed.duration
        } else if let first = outcome.tracks.first {
            session.duration = first.duration
        }

        var note = "Recovered after an interrupted recording"
        if !outcome.lostSegments.isEmpty {
            // Stated in the session rather than only logged: the user is
            // entitled to know the tail is missing instead of wondering why
            // the meeting ends mid-sentence.
            note += "; the final \(outcome.lostSegments.count) segment(s) were still being "
                  + "written and could not be read"
        }
        session.stopReasonDescription = note

        do {
            try store.save(session)
            outcome.session = session
        } catch {
            outcome.failures.append("could not save the repaired session: \(error.localizedDescription)")
        }
        return outcome
    }

    /// Why a reassembly produced nothing, in the user's terms.
    ///
    /// Phrased around what was attempted and what was found rather than around
    /// the API that refused, because this string is what the app shows when
    /// the answer is "your audio is gone" — the one message in recovery that
    /// must not read as an internal error code.
    private func explainNoAudio(_ orphan: Orphan, _ outcome: Outcome) -> String {
        let offered = outcome.offeredSegments
        let sources = orphan.sources.map(\.displayName).joined(separator: ", ")
        var text = "Scribe tried to join \(offered) segment(s) from \(sources) "
                 + "and could not read audio from any of them. "

        let unfinalised = outcome.unfinalisedSegments.count
        let truncated = outcome.lostSegments.count - unfinalised
        if unfinalised == offered {
            text += "Every segment was still being written when the recording stopped, so none "
                  + "of them ever received the index that describes where the audio inside "
                  + "begins and ends. The sound data is in the files, but without that index "
                  + "macOS cannot decode it."
        } else if unfinalised > 0 {
            text += "\(unfinalised) segment(s) were still being written and never received "
                  + "their audio index, and \(truncated) had an index but could not hand over "
                  + "the audio behind it."
        } else {
            text += "Each segment listed audio that turned out to be missing when Scribe went "
                  + "to copy it, which happens when a recording is cut off mid-write."
        }

        // Anything the join reported *beyond* "nothing was inserted" is news —
        // a folder that could not be written to, say — and belongs in front of
        // the user. The generic message is not: it is this same fact once per
        // source, and appending it turns a readable explanation into a dump.
        let extra = outcome.failures.filter {
            !$0.hasSuffix(AudioConcatenator.nothingInsertedMessage)
        }
        if !extra.isEmpty {
            text += " Also: " + extra.joined(separator: "; ") + "."
        }
        return text
    }
}
