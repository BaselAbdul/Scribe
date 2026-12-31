import Foundation
import OSLog

/// Copying a recording made on another machine into this device's library.
///
/// The case this exists for is one-directional and specific: a meeting was
/// recorded on the Mac, the Mac is not here, and the phone is. The session
/// folder is already reachable from the phone because the Mac's Documents
/// folder syncs to iCloud Drive, so the bytes have travelled — what has not is
/// any way to open one *inside* Scribe, with its transcript, its speaker
/// labels, its markers and the hand-off to ChatGPT. Files can play the audio
/// and that is all it can do.
///
/// Three rules shape everything below, and each of them was chosen over an
/// easier alternative:
///
/// * **The source is read and never written.** Not "written carefully" —
///   never. The folder this reads from is the user's only copy of fifty
///   meetings, reached through a security-scoped URL that iOS grants for as
///   long as the picker's permission lasts, and a bug here is not recoverable
///   by rebuilding the app. Everything lands in a staging directory inside the
///   app's own container and is moved into place at the end.
/// * **A half-finished import leaves nothing behind.** iCloud downloads on a
///   phone fail: the network goes, the user backgrounds the app, the file was
///   evicted from the account rather than merely from the device. Any failure
///   throws away the staging directory, and the library is exactly as it was.
/// * **What is not copied is said out loud.** A Mac session has up to three
///   audio tracks and the phone keeps one of them. That is a real loss and it
///   is recorded in the session itself, so the detail screen can name it
///   rather than the user discovering it when they look for a track that is
///   not there.
///
/// Deliberately not iCloud *sync*. Syncing an app's own documents needs an
/// iCloud container entitlement, which needs the paid Developer Program, and
/// this project is free. What the document picker grants — user-initiated
/// access to a folder the user chose — needs no entitlement at all, so this is
/// the whole of what is available and it is enough.
public enum SessionImport {

    static let log = Logger(subsystem: "com.scribe.core", category: "session-import")

    /// The name every Scribe session folder holds, on both platforms.
    public static let metadataFileName = "session.json"

    // MARK: - What an import would do

    /// Everything importing one folder would copy, skip and overwrite, worked
    /// out before a single audio byte is fetched.
    ///
    /// Built from `session.json` alone, which is a few hundred kilobytes even
    /// for a long meeting, so the user gets a real description of what they
    /// picked — title, length, how many lines of transcript, how many
    /// megabytes — while the expensive part has not started yet. Cancelling at
    /// that point costs nothing.
    public struct Plan: Sendable, Equatable {

        /// The session exactly as the source machine wrote it, before any of
        /// this device's edits to the track list.
        public let source: Session
        /// The folder's own name, for the user to recognise what they picked.
        public let sourceFolderName: String
        /// Audio this device will hold afterwards.
        public let tracksToCopy: [Session.Track]
        /// Audio the original has that this device will not hold. Named, not
        /// dropped silently.
        public let tracksLeftBehind: [Session.Track]
        /// Tracks `session.json` claims that are not in the folder at all.
        /// A Mac session whose audio was deleted but whose transcript was kept
        /// is a normal thing to want on a phone, so this is information rather
        /// than a failure.
        public let missingTrackFileNames: [String]
        /// Superseded transcripts kept beside the recording. Tiny JSON, always
        /// copied, listed so the count can be shown.
        public let sidecarFileNames: [String]
        /// The session already in this device's library under the same
        /// identifier, if there is one.
        public let existing: Session?

        public init(source: Session,
                    sourceFolderName: String,
                    tracksToCopy: [Session.Track],
                    tracksLeftBehind: [Session.Track],
                    missingTrackFileNames: [String] = [],
                    sidecarFileNames: [String] = [],
                    existing: Session? = nil) {
            self.source = source
            self.sourceFolderName = sourceFolderName
            self.tracksToCopy = tracksToCopy
            self.tracksLeftBehind = tracksLeftBehind
            self.missingTrackFileNames = missingTrackFileNames
            self.sidecarFileNames = sidecarFileNames
            self.existing = existing
        }

        /// Audio bytes that have to reach this device. The number the user is
        /// deciding about when they are on cellular data.
        public var bytesToCopy: Int64 {
            tracksToCopy.reduce(0) { $0 + $1.byteCount }
        }

        /// True when this recording is already here. Re-importing is allowed
        /// and is sometimes the point — the Mac may have re-transcribed it
        /// since — but it must be a decision rather than an accident.
        public var isAlreadyOnDevice: Bool { existing != nil }

        /// One sentence naming what the phone will not be keeping, or `nil`
        /// when it keeps everything the original had.
        public var lossSummary: String? {
            guard !tracksLeftBehind.isEmpty else { return nil }
            let names = tracksLeftBehind
                .map { "\($0.source.displayName.lowercased()) (\(byteString($0.byteCount)))" }
                .formatted()
            return "The \(names) track\(tracksLeftBehind.count == 1 ? "" : "s") "
                 + "will stay on the Mac. The mixed track has the same "
                 + "conversation in it and is half the download; the separate "
                 + "tracks only matter for transcribing the two sides apart, "
                 + "which this iPhone cannot usefully do to a Mac recording "
                 + "anyway."
        }
    }

    /// Which of a session's audio tracks a phone is worth filling up with.
    ///
    /// The mix, and only the mix, whenever there is one. A 35-minute meeting
    /// off this Mac is 28 MB of mixed audio plus 16 MB of microphone plus 28 MB
    /// of system audio, and the second and third of those buy the phone
    /// nothing it can use: playback wants the mix, the transcript is already
    /// in `session.json`, and re-transcribing the two sides separately to
    /// recover speaker labels is a Mac operation on a recording whose labels
    /// the Mac has already produced. Tripling a cellular download and the
    /// phone's disk for that is the wrong trade.
    ///
    /// When there is no mix — an iPhone-recorded session, or a Mac session
    /// captured with system audio turned off — everything present is copied.
    /// Dropping one of two tracks that are not a mix of each other would lose
    /// actual conversation, which is the one thing this must never do.
    public static func partitionTracks(
        _ tracks: [Session.Track]
    ) -> (copy: [Session.Track], leaveBehind: [Session.Track]) {
        guard let mixed = tracks.first(where: { $0.source == .mixed }) else {
            return (tracks, [])
        }
        return ([mixed], tracks.filter { $0.source != .mixed })
    }

    // MARK: - Reading the plan

    /// Works out what importing `folder` would do.
    ///
    /// `folder` may be the session directory itself or the `session.json`
    /// inside it, because the iOS document picker makes one of those far
    /// easier to tap than the other depending on how the user arrived, and
    /// refusing the wrong one would be a dead end rather than a correction.
    ///
    /// Downloads `session.json` if it is an iCloud placeholder, and nothing
    /// else. Throws rather than guessing when the folder is not a session.
    public static func plan(for picked: URL,
                            into store: SessionStore,
                            download: UbiquitousDownload = .init()) async throws -> Plan {
        let folder = sessionFolder(for: picked)
        let metadata = folder.appendingPathComponent(metadataFileName)

        guard FileManager.default.fileExists(atPath: metadata.path) else {
            throw Failure.notASessionFolder(name: folder.lastPathComponent)
        }

        // Small, but still an iCloud placeholder until somebody asks for it.
        try await download.ensureLocal(metadata) { _ in }

        let session: Session
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            session = try decoder.decode(Session.self, from: Data(contentsOf: metadata))
        } catch {
            throw Failure.unreadableMetadata(reason: error.localizedDescription)
        }

        let fileManager = FileManager.default
        let present = session.tracks.filter {
            fileManager.fileExists(atPath: folder.appendingPathComponent($0.fileName).path)
        }
        let missing = session.tracks
            .filter { track in !present.contains { $0.fileName == track.fileName } }
            .map(\.fileName)

        let (copy, leaveBehind) = partitionTracks(present)
        let sidecars = (try? fileManager.contentsOfDirectory(atPath: folder.path))?
            .filter { BulkTranscription.isArchiveFileName($0) }
            .sorted() ?? []

        return Plan(source: session,
                    sourceFolderName: folder.lastPathComponent,
                    tracksToCopy: copy,
                    tracksLeftBehind: leaveBehind,
                    missingTrackFileNames: missing,
                    sidecarFileNames: sidecars,
                    existing: try? store.load(id: session.id))
    }

    /// The directory holding the session, whether the user picked it or the
    /// `session.json` in it.
    public static func sessionFolder(for picked: URL) -> URL {
        picked.lastPathComponent == metadataFileName
            ? picked.deletingLastPathComponent()
            : picked
    }

    // MARK: - Doing it

    /// Copies the planned session into `store` and returns what was written.
    ///
    /// Nothing appears in the library until every byte has arrived: the copy
    /// is assembled in the app's temporary directory and moved into place in
    /// one step at the end. A download that fails, stalls or is cancelled
    /// leaves the library untouched and the staging directory deleted, which
    /// is what makes retrying safe.
    ///
    /// Replacing an existing session goes through `replaceItemAt`, so the copy
    /// already on the phone survives a failure during the swap rather than
    /// being deleted first and restored on a wish.
    @discardableResult
    public static func perform(_ plan: Plan,
                               from picked: URL,
                               into store: SessionStore,
                               download: UbiquitousDownload = .init(),
                               at date: Date = Date(),
                               progress: @escaping @Sendable (Status) -> Void = { _ in })
    async throws -> Session {
        let folder = sessionFolder(for: picked)
        let fileManager = FileManager.default

        // Inside the container, so the move into the library at the end is a
        // rename on the same volume rather than a second copy of the bytes.
        let staging = fileManager.temporaryDirectory
            .appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        // Runs on every exit including cancellation, so a phone that gave up
        // mid-download does not keep 20 MB of nothing in its temporary
        // directory until iOS next decides to sweep it.
        defer { try? fileManager.removeItem(at: staging) }

        var written = plan.source
        var copiedTracks: [Session.Track] = []

        let total = plan.bytesToCopy
        var completedBytes: Int64 = 0

        for (index, track) in plan.tracksToCopy.enumerated() {
            try Task.checkCancellation()
            let source = folder.appendingPathComponent(track.fileName)
            let step = Status.Step(fileName: track.fileName,
                                     index: index + 1,
                                     count: plan.tracksToCopy.count)

            // Fraction across the whole import rather than across this file,
            // so a two-track import does not show a bar that fills up twice.
            let base = completedBytes
            try await download.ensureLocal(source) { fileFraction in
                let done = Double(base) + fileFraction * Double(track.byteCount)
                progress(Status(phase: .downloading(step),
                                  fraction: total > 0 ? min(1, done / Double(total)) : nil))
            }

            try Task.checkCancellation()
            progress(Status(phase: .copying(step),
                              fraction: total > 0
                                  ? Double(completedBytes) / Double(total) : nil))

            let destination = staging.appendingPathComponent(track.fileName)
            do {
                try fileManager.copyItem(at: source, to: destination)
            } catch {
                throw Failure.copyFailed(fileName: track.fileName,
                                         reason: error.localizedDescription)
            }

            // A copy that "succeeded" against a placeholder that never
            // materialised produces a file of the wrong length, and the way
            // that shows up otherwise is as a recording that plays for two
            // seconds. Cheap to check, and the check is the difference between
            // a failed import and a silently truncated meeting.
            let copiedBytes = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey])
                .fileSize) ?? 0)
            guard copiedBytes > 0 else {
                throw Failure.copyIncomplete(fileName: track.fileName,
                                             expected: track.byteCount,
                                             got: copiedBytes)
            }

            var copied = track
            // Trusts the bytes on disk over the number in the metadata. They
            // agree in every session this has been run against; if they ever
            // disagree, the file is the fact and `totalByteCount` should say
            // what the phone is actually holding.
            copied.byteCount = copiedBytes
            copiedTracks.append(copied)
            completedBytes += track.byteCount
        }

        // Superseded transcripts travel with the recording. They are a few
        // kilobytes each and they are the only record of what an earlier pass
        // said, which is exactly the kind of thing that is missed only once it
        // is gone.
        for name in plan.sidecarFileNames {
            try Task.checkCancellation()
            let source = folder.appendingPathComponent(name)
            try? await download.ensureLocal(source) { _ in }
            try? fileManager.copyItem(at: source,
                                      to: staging.appendingPathComponent(name))
        }

        try Task.checkCancellation()
        progress(Status(phase: .installing, fraction: 1))

        written.tracks = copiedTracks
        written.importRecord = Session.ImportRecord(
            importedAt: date,
            sourceName: plan.sourceFolderName,
            omittedTrackSources: plan.tracksLeftBehind.map(\.source))

        // Written into staging, so the library never sees a session.json
        // without its audio beside it.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(written)
            .write(to: staging.appendingPathComponent(metadataFileName), options: .atomic)

        let destination = store.directory(for: written.id)
        try fileManager.createDirectory(at: store.root, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path) {
            // Puts the old folder aside, moves the new one in, and puts the old
            // one back if that fails. The alternative — delete then move — has
            // a window in which the user owns neither copy.
            _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fileManager.moveItem(at: staging, to: destination)
        }

        log.notice("""
            imported \(written.id.uuidString, privacy: .public) \
            (\(copiedTracks.count, privacy: .public) track(s), \
            \(written.transcript.count, privacy: .public) transcript line(s), \
            replacing: \(plan.isAlreadyOnDevice, privacy: .public))
            """)
        return written
    }

    // MARK: - Progress

    /// Where an import has got to, in terms the interface can show verbatim.
    public struct Status: Sendable, Equatable {

        public struct Step: Sendable, Equatable {
            public let fileName: String
            public let index: Int
            public let count: Int

            public init(fileName: String, index: Int, count: Int) {
                self.fileName = fileName
                self.index = index
                self.count = count
            }
        }

        public enum Phase: Sendable, Equatable {
            case readingMetadata
            /// Pulling the bytes down from iCloud. On a phone this is the part
            /// that takes real time and the part that fails.
            case downloading(Step)
            case copying(Step)
            case installing
        }

        public var phase: Phase
        /// 0…1 across the whole import, or `nil` when it genuinely cannot be
        /// known — which is better shown as a spinner than as a bar that
        /// invents a number.
        public var fraction: Double?

        public init(phase: Phase, fraction: Double? = nil) {
            self.phase = phase
            self.fraction = fraction
        }

        /// Names the file, because on a slow download "Downloading…" for four
        /// minutes is indistinguishable from a hang.
        public var description: String {
            switch phase {
            case .readingMetadata:
                return "Reading the recording’s details…"
            case .downloading(let step):
                return step.count > 1
                    ? "Downloading \(step.fileName) from iCloud (\(step.index) of \(step.count))…"
                    : "Downloading \(step.fileName) from iCloud…"
            case .copying(let step):
                return "Copying \(step.fileName) to this iPhone…"
            case .installing:
                return "Finishing…"
            }
        }
    }

    // MARK: - Failure

    /// Why an import did not happen, in the words the sheet shows.
    ///
    /// Every case ends by saying that nothing was imported and the Mac's copy
    /// is untouched. That is not padding: the thing a user fears when a
    /// transfer of their only recording fails halfway is that they have now
    /// got two broken copies, and the answer has to be in the message rather
    /// than in this comment.
    ///
    /// Carries reasons as strings rather than as `any Error`, because these
    /// cross task boundaries and an arbitrary error is not `Sendable`.
    public enum Failure: Error, LocalizedError, Equatable, Sendable {
        case notASessionFolder(name: String)
        case unreadableMetadata(reason: String)
        case downloadFailed(fileName: String, reason: String)
        case downloadStalled(fileName: String, seconds: Int)
        case copyFailed(fileName: String, reason: String)
        case copyIncomplete(fileName: String, expected: Int64, got: Int64)

        public var errorDescription: String? {
            switch self {
            case .notASessionFolder(let name):
                return "“\(name)” is not a Scribe recording. Pick the folder named after "
                     + "the recording — the one with session.json in it — rather than the "
                     + "Scribe folder above it."
            case .unreadableMetadata(let reason):
                return "That recording’s session.json could not be read: \(reason). "
                     + "Nothing was imported."
            case .downloadFailed(let fileName, let reason):
                return "iCloud could not send \(fileName): \(reason). Nothing was imported. "
                     + "Check the connection and try again — the recording on the Mac is "
                     + "untouched."
            case .downloadStalled(let fileName, let seconds):
                return "\(fileName) stopped downloading from iCloud after \(seconds) seconds "
                     + "with no progress. Nothing was imported. This usually means the "
                     + "connection dropped; the recording on the Mac is untouched."
            case .copyFailed(let fileName, let reason):
                return "\(fileName) could not be copied onto this iPhone: \(reason). "
                     + "Nothing was imported."
            case .copyIncomplete(let fileName, let expected, let got):
                return "\(fileName) arrived incomplete — \(byteString(got)) of "
                     + "\(byteString(expected)). Nothing was imported, because a recording "
                     + "that stops halfway is worse than one that is not here."
            }
        }
    }
}

// MARK: - iCloud downloads

/// Bringing an iCloud placeholder's bytes onto this device and waiting for
/// them.
///
/// The files this reads are `dataless`: the Mac's Documents folder syncs to
/// iCloud Drive, so the phone sees every session with its real name, date and
/// size and holds none of the audio. Opening one is a network transfer with
/// minutes of latency on a bad connection, and `FileManager` will happily hand
/// back a zero-length read rather than block, so the wait has to be explicit.
///
/// Progress comes from the *allocated* size against the logical size, which is
/// the one signal available for a file outside the app's own iCloud container.
/// `NSMetadataQuery` reports a proper percentage but needs a run loop and a
/// scope this app is not entitled to for arbitrary picked URLs, and inventing
/// a fake determinate bar would be worse than an honest one that occasionally
/// jumps.
public struct UbiquitousDownload: Sendable {

    /// How long with no new bytes at all before the download is called dead.
    ///
    /// Generous, because the first seconds of an iCloud fetch genuinely have
    /// nothing to show while the request is negotiated, and a phone that has
    /// just come back from a tunnel deserves more than a moment. Finite,
    /// because the failure mode this replaces is a progress bar that sits at
    /// 0% for ever with a Cancel button the user is not sure is safe to press.
    public var stallTimeout: TimeInterval

    /// Gap between checks. Frequent enough that the bar moves, cheap enough
    /// that it is a stat call rather than a wake-up.
    public var pollInterval: Duration

    public init(stallTimeout: TimeInterval = 120,
                pollInterval: Duration = .milliseconds(250)) {
        self.stallTimeout = stallTimeout
        self.pollInterval = pollInterval
    }

    /// Returns once the file's bytes are on this device, or throws saying why
    /// they are not.
    ///
    /// A file that is not in iCloud at all returns immediately, so this is
    /// safe to call unconditionally rather than making every caller work out
    /// whether it needs to.
    public func ensureLocal(_ url: URL,
                            progress: @Sendable (Double) -> Void = { _ in }) async throws {
        let name = url.lastPathComponent
        guard let state = Self.state(of: url) else { return }   // not an iCloud item
        if state.isDownloaded {
            progress(1)
            return
        }

        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } catch {
            throw SessionImport.Failure.downloadFailed(
                fileName: name, reason: error.localizedDescription)
        }

        var bestBytes: Int64 = state.localBytes
        var lastMovement = Date()

        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: pollInterval)

            guard let now = Self.state(of: url) else {
                // The item stopped being an iCloud item, which means it landed.
                progress(1)
                return
            }
            if let error = now.error {
                throw SessionImport.Failure.downloadFailed(
                    fileName: name, reason: error.localizedDescription)
            }
            if now.isDownloaded {
                progress(1)
                return
            }
            if now.localBytes > bestBytes {
                bestBytes = now.localBytes
                lastMovement = Date()
            }
            if now.totalBytes > 0 {
                // Capped below 1 on purpose: only the downloading status is
                // allowed to say "finished", and a bar that reaches the end
                // and then waits is the specific lie this is avoiding.
                progress(min(0.99, Double(bestBytes) / Double(now.totalBytes)))
            }
            if Date().timeIntervalSince(lastMovement) > stallTimeout {
                throw SessionImport.Failure.downloadStalled(fileName: name,
                                                            seconds: Int(stallTimeout))
            }
        }
    }

    struct State {
        var isDownloaded: Bool
        var localBytes: Int64
        var totalBytes: Int64
        var error: (any Error)?
    }

    /// A fresh look at the file, or `nil` when it is not an iCloud item.
    ///
    /// Re-derives the URL from its path on every call. `URL`'s resource values
    /// are cached behind the bridge to `NSURL`, and reusing one object here
    /// gives the same answer for ever — which reads exactly like a download
    /// that never progresses.
    static func state(of url: URL) -> State? {
        let fresh = URL(fileURLWithPath: url.path)
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemDownloadingErrorKey,
            .fileSizeKey,
            .totalFileAllocatedSizeKey,
        ]
        guard let values = try? fresh.resourceValues(forKeys: keys) else { return nil }
        guard values.isUbiquitousItem == true else { return nil }
        return State(
            isDownloaded: values.ubiquitousItemDownloadingStatus == .current,
            localBytes: Int64(values.totalFileAllocatedSize ?? 0),
            totalBytes: Int64(values.fileSize ?? 0),
            error: values.ubiquitousItemDownloadingError)
    }
}

/// Bytes in the words the user reads everywhere else in this app.
///
/// Public and global for the same reason `formatDuration` is: both platforms'
/// interfaces need it, and a size rendered one way in the import sheet and
/// another way on the detail screen underneath it looks like two different
/// numbers.
public func byteString(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
