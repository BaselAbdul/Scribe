import CryptoKit
import Foundation

/// How to lay out the audio in an export.
public enum AudioExportLayout: String, Sendable, Codable, CaseIterable {
    /// One `.m4a`: the stereo mix the user plays back.
    case mixed
    /// The microphone and system-audio tracks as separate `.m4a` files, so
    /// either side of the conversation can be worked on alone.
    case separateTracks

    public var displayName: String {
        switch self {
        case .mixed: "Mixed"
        case .separateTracks: "Separate Tracks"
        }
    }
}

public enum SessionExportError: Error, Sendable, Equatable, LocalizedError {
    /// The session's metadata lists no audio at all.
    case noAudioTracks(sessionID: UUID)
    /// A track is listed in `session.json` but its file is gone.
    case audioFileMissing(URL)
    /// Something already occupies the destination and is not a folder.
    case destinationIsNotADirectory(URL)
    /// The destination folder already exists and `overwrite` was not set.
    case destinationExists(URL)
    /// The copy produced different bytes from the source. Should be
    /// impossible; checked anyway, because a silently truncated audio export
    /// is indistinguishable from a short meeting.
    case copyIntegrityFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .noAudioTracks:
            "This recording has no audio files to export."
        case .audioFileMissing(let url):
            "The audio file \(url.lastPathComponent) is missing from the recording folder."
        case .destinationIsNotADirectory(let url):
            "\(url.lastPathComponent) is a file, not a folder."
        case .destinationExists(let url):
            "\(url.lastPathComponent) already exists."
        case .copyIntegrityFailed(let url):
            "The copy of \(url.lastPathComponent) did not match the original and was discarded."
        }
    }
}

/// One file an export produced.
public struct ExportedFile: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable {
        case audio
        case transcript
        case metadata
    }

    public var kind: Kind
    public var fileName: String
    public var byteCount: Int64
    /// Which capture path, for `kind == .audio`.
    public var source: AudioSource?
    /// Which text format, for `kind == .transcript`.
    public var format: TranscriptExportFormat?
    /// Lowercase hex SHA-256. For audio this is compared against the source
    /// file, which is what makes "lossless" a checked claim rather than a
    /// property of the word "copy".
    public var sha256: String

    public init(kind: Kind,
                fileName: String,
                byteCount: Int64,
                source: AudioSource? = nil,
                format: TranscriptExportFormat? = nil,
                sha256: String) {
        self.kind = kind
        self.fileName = fileName
        self.byteCount = byteCount
        self.source = source
        self.format = format
        self.sha256 = sha256
    }
}

/// What a combined export wrote, and where.
public struct CombinedExport: Sendable, Codable, Equatable {
    public var directory: URL
    public var files: [ExportedFile]

    public var totalByteCount: Int64 { files.reduce(0) { $0 + $1.byteCount } }
    public var audioFiles: [ExportedFile] { files.filter { $0.kind == .audio } }
    public var transcriptFiles: [ExportedFile] { files.filter { $0.kind == .transcript } }
}

/// Writes a finished session out of the app: its audio, its transcript in
/// every text format, and its metadata.
///
/// Strictly filesystem-local. The only frameworks in scope are Foundation and
/// CryptoKit, so there is no code path here that could reach the network even
/// by accident — `Scripts/verify-export.sh` re-checks that by looking for
/// networking symbols in the built binary rather than trusting this comment.
///
/// Audio is *copied*, never re-encoded. The rolling segments were already
/// concatenated into an `.m4a` of AAC frames when the recording stopped, so
/// the export is a byte-identical copy and the SHA-256 in the manifest proves
/// it.
public struct SessionExporter: Sendable {

    public let store: SessionStore
    public let transcriptExporter: TranscriptExporter

    public init(store: SessionStore = SessionStore(),
                scriptPreference: ScriptPreference = .urduNastaliq) {
        self.store = store
        self.transcriptExporter = TranscriptExporter(scriptPreference: scriptPreference)
    }

    /// Version of the manifest shape, so a reader can reject one it does not
    /// understand.
    public static let manifestVersion = 1

    /// Default place for exports, kept inside the app's own folder so a user
    /// who never picks a destination still knows where things went, and so
    /// nothing is written outside `~/Documents/Scribe`.
    public var defaultExportRoot: URL {
        store.root.appendingPathComponent("Exports", isDirectory: true)
    }

    // MARK: - Audio

    /// The tracks a given layout wants, in a stable presentation order.
    ///
    /// Falls back rather than failing: a session recorded with the microphone
    /// off has no mic track, and a mixed export of it should still produce the
    /// audio that does exist instead of an error about a track the user never
    /// asked to record.
    public func audioTracks(for session: Session,
                            layout: AudioExportLayout) throws -> [Session.Track] {
        guard !session.tracks.isEmpty else {
            throw SessionExportError.noAudioTracks(sessionID: session.id)
        }
        switch layout {
        case .mixed:
            if let mixed = session.tracks.first(where: { $0.source == .mixed }) { return [mixed] }
            // No mix: the single source that was recorded *is* the mix.
            return [session.tracks[0]]
        case .separateTracks:
            let separate = session.tracks.filter { $0.source != .mixed }
            return separate.isEmpty ? [session.tracks[0]] : separate
        }
    }

    /// Copies one session's audio into `directory`.
    @discardableResult
    public func exportAudio(_ session: Session,
                            layout: AudioExportLayout,
                            to directory: URL) throws -> [ExportedFile] {
        try ensureDirectory(directory)
        let tracks = try audioTracks(for: session, layout: layout)
        let base = TranscriptExporter.sanitizedBaseName(session.title,
                                                        reservingBytes: audioSuffixBudget(for: tracks))
        return try tracks.map { track in
            let destination = directory.appendingPathComponent(audioFileName(base: base,
                                                                            track: track,
                                                                            among: tracks))
            return try copyAudio(track, in: session, to: destination)
        }
    }

    /// Copies the mixed audio to one exact destination — what an
    /// `NSSavePanel` hands back, extension and overwrite already settled.
    @discardableResult
    public func exportAudio(_ session: Session, toFile destination: URL) throws -> ExportedFile {
        let tracks = try audioTracks(for: session, layout: .mixed)
        guard let track = tracks.first else {
            throw SessionExportError.noAudioTracks(sessionID: session.id)
        }
        return try copyAudio(track, in: session, to: destination)
    }

    /// `"Weekly Sync.m4a"` for a lone file, `"Weekly Sync (Microphone).m4a"`
    /// when more than one is going into the same folder.
    private func audioFileName(base: String, track: Session.Track,
                               among tracks: [Session.Track]) -> String {
        guard tracks.count > 1 else { return "\(base).m4a" }
        return "\(base) (\(track.source.displayName)).m4a"
    }

    /// Longest suffix any of these tracks will append, so the Nastaliq
    /// truncation reserves enough bytes for the worst case rather than for the
    /// first one.
    private func audioSuffixBudget(for tracks: [Session.Track]) -> Int {
        guard tracks.count > 1 else { return ".m4a".utf8.count }
        let widest = tracks.map { " (\($0.source.displayName)).m4a".utf8.count }.max() ?? 0
        return widest
    }

    /// Byte-for-byte copy, verified.
    private func copyAudio(_ track: Session.Track,
                           in session: Session,
                           to destination: URL) throws -> ExportedFile {
        let source = store.url(for: track, in: session)
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw SessionExportError.audioFileMissing(source)
        }

        // Read-hash-write rather than `copyItem`, because the hash has to be of
        // what actually landed on disk. A multi-hour recording at 64 kbps is
        // ~90 MB, which is fine to hold briefly; this is a user-initiated
        // export, not a per-frame path.
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        let sourceDigest = Self.hex(SHA256.hash(data: data))

        try? FileManager.default.removeItem(at: destination)
        try data.write(to: destination, options: .atomic)

        let written = try Data(contentsOf: destination, options: .mappedIfSafe)
        guard Self.hex(SHA256.hash(data: written)) == sourceDigest else {
            try? FileManager.default.removeItem(at: destination)
            throw SessionExportError.copyIntegrityFailed(destination)
        }

        return ExportedFile(kind: .audio,
                            fileName: destination.lastPathComponent,
                            byteCount: Int64(written.count),
                            source: track.source,
                            sha256: sourceDigest)
    }

    // MARK: - Combined

    /// Writes a self-contained folder: the audio, the transcript in every
    /// requested text format, the session metadata and a manifest.
    ///
    /// The folder is created *inside* `parentDirectory` and named after the
    /// session, so pointing this at `~/Documents/Scribe/Exports` twice does
    /// not merge two meetings into one directory.
    @discardableResult
    public func exportCombined(_ session: Session,
                               layout: AudioExportLayout = .mixed,
                               formats: [TranscriptExportFormat] = TranscriptExportFormat.allCases,
                               to parentDirectory: URL,
                               overwrite: Bool = false) throws -> CombinedExport {
        try ensureDirectory(parentDirectory)

        let folderName = TranscriptExporter.sanitizedBaseName(session.title)
        let directory = parentDirectory.appendingPathComponent(folderName, isDirectory: true)

        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw SessionExportError.destinationIsNotADirectory(directory)
            }
            guard overwrite else { throw SessionExportError.destinationExists(directory) }
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        var files: [ExportedFile] = []

        // Audio first: it is the part that cannot be regenerated, so if the
        // disk fills partway through an export the irreplaceable half is
        // already written.
        files += try exportAudio(session, layout: layout, to: directory)

        let base = TranscriptExporter.sanitizedBaseName(session.title, reservingBytes: 5)
        for format in formats {
            let data = try transcriptExporter.render(session.transcript,
                                                     session: session,
                                                     format: format)
            let url = directory.appendingPathComponent("\(base).\(format.fileExtension)")
            try data.write(to: url, options: .atomic)
            files.append(ExportedFile(kind: .transcript,
                                      fileName: url.lastPathComponent,
                                      byteCount: Int64(data.count),
                                      format: format,
                                      sha256: Self.hex(SHA256.hash(data: data))))
        }

        // The whole session value, including the pause timeline and the track
        // table, re-encoded rather than copied from the recording folder so
        // that a renamed session exports under its current name.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let sessionData = try encoder.encode(session)
        let sessionURL = directory.appendingPathComponent("session.json")
        try sessionData.write(to: sessionURL, options: .atomic)
        files.append(ExportedFile(kind: .metadata,
                                  fileName: "session.json",
                                  byteCount: Int64(sessionData.count),
                                  sha256: Self.hex(SHA256.hash(data: sessionData))))

        // The manifest lists everything above, so it is written last and does
        // not describe itself.
        let manifest = Manifest(manifestVersion: Self.manifestVersion,
                                generator: "Scribe",
                                exportedAt: Date(),
                                audioLayout: layout,
                                scriptPreference: transcriptExporter.scriptPreference,
                                sessionID: session.id,
                                sessionTitle: session.title,
                                sessionDuration: session.duration,
                                segmentCounts: Dictionary(
                                    session.tracks.map { ($0.source.rawValue, $0.segmentCount) },
                                    uniquingKeysWith: { a, _ in a }),
                                transcriptSegmentCount: session.transcript.count,
                                files: files)
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: directory.appendingPathComponent("manifest.json"),
                               options: .atomic)

        return CombinedExport(directory: directory, files: files)
    }

    /// Index of a combined export.
    public struct Manifest: Sendable, Codable, Equatable {
        public var manifestVersion: Int
        public var generator: String
        public var exportedAt: Date
        public var audioLayout: AudioExportLayout
        public var scriptPreference: ScriptPreference
        public var sessionID: UUID
        public var sessionTitle: String
        public var sessionDuration: TimeInterval
        /// Per source, how many rolling segments were concatenated to make the
        /// track. Carried into the export because it is the evidence that
        /// stitching happened, and it is not recoverable from the audio.
        public var segmentCounts: [String: Int]
        public var transcriptSegmentCount: Int
        public var files: [ExportedFile]
    }

    // MARK: - Helpers

    private func ensureDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw SessionExportError.destinationIsNotADirectory(directory)
            }
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private static func hex(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
