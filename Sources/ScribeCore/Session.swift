import Foundation

/// One recording, on disk at `~/Documents/Scribe/<id>/`.
public struct Session: Sendable, Codable, Identifiable, Equatable {
    public let id: UUID
    public var title: String
    public let createdAt: Date
    /// Recorded audio duration, excluding pauses.
    public var duration: TimeInterval
    public var timeline: RecordingTimeline
    /// One entry per capture path. Mic and system audio are kept as separate
    /// files in addition to the mix, so either can be recovered on its own.
    public var tracks: [Track]
    public var pauseCount: Int
    public var stopReasonDescription: String?
    public var timerLimit: TimeInterval?
    /// Populated by the later transcription milestone.
    public var transcript: [TranscriptSegment]

    /// Which capture paths the recording was *meant* to have.
    ///
    /// Optional, and optional on purpose rather than as an oversight. Every
    /// `session.json` written before this field existed decodes with it `nil`,
    /// and `nil` says the honest thing — "this recording predates the
    /// distinction" — rather than asserting a profile it was never recorded
    /// under. The synthesized decoder requires every non-optional key to be
    /// present, so a non-optional field here would have made every existing
    /// session unreadable.
    ///
    /// It exists so that a session AirDropped from an iPhone to the Mac reads
    /// as deliberately microphone-only rather than as a Mac recording whose
    /// system-audio and mixed tracks went missing.
    public var captureProfile: CaptureProfile?

    /// Stretches of the recording where capture was taken away by the system.
    ///
    /// Only iOS produces these: an `AVAudioSession` interruption — a phone
    /// call, Siri, another app taking the input — stops audio arriving whether
    /// or not the app agrees. The recording continues afterwards, so the file
    /// is shorter than the wall clock and has a hole in the middle of it, and
    /// a transcript with a gap it cannot account for is worse than one that
    /// says where the gap is. Handled the same way as `Track.stitchError`: the
    /// facts are recorded here and the interface tells the user, rather than
    /// the app quietly presenting a partial recording as a whole one.
    ///
    /// `nil` rather than `[]` for legacy sessions, for the same decoding
    /// reason as `captureProfile`, and because "never tracked" and "tracked,
    /// none happened" are different claims.
    public var interruptions: [Interruption]?

    /// Stretches where the microphone was not being written, and why.
    ///
    /// A recording with system audio in it and no microphone for four minutes
    /// is indistinguishable, from the transcript alone, from a recording whose
    /// microphone broke. One of those is the user muting themselves and the
    /// other is a fault, and the difference matters enough to write down: a
    /// transcript gap that says "you were muted from 04:12 to 08:30" is
    /// information, and the same gap with nothing attached is a bug report.
    ///
    /// `nil` rather than `[]` for legacy sessions, for the same decoding reason
    /// as `captureProfile`.
    public var microphoneGaps: [MicrophoneGap]?

    /// Who asked for this recording.
    ///
    /// This field is what makes bounded retention safe to have at all. Always
    /// Listening deletes its own recordings after a while, and the only thing
    /// standing between that rule and a recording the user made deliberately is
    /// this tag — so the deletion side is written to require an exact
    /// `.alwaysListening` match rather than to exclude `.manual`.
    ///
    /// Optional for the same decoding reason as `captureProfile`, and the
    /// optionality is load-bearing here rather than merely convenient: every
    /// session recorded before this field existed decodes with it `nil`, and
    /// `nil` is not `.alwaysListening`, so the entire existing library is
    /// outside the deletion rule by construction rather than by a check
    /// somebody has to remember to write.
    public var origin: Origin?

    /// Moments the user flagged while the recording was happening.
    ///
    /// Optional for the same decoding reason as `captureProfile`: every
    /// existing `session.json` decodes with it `nil`, and "never had markers"
    /// and "had none" are not worth distinguishing here.
    public var markers: [Marker]?

    /// Text read off the screen while this was recording.
    ///
    /// Timestamped on the same media clock as `transcript`, so a slide and the
    /// speech it was shown under line up across pauses.
    ///
    /// Optional for the same decoding reason as `captureProfile`, and here the
    /// distinction it preserves is one the interface has to draw: `nil` means
    /// this recording never watched the screen, and `[]` means it watched and
    /// there was nothing readable. A transcript with no screen text beside it is
    /// otherwise indistinguishable from one where capture was off, and only one
    /// of those is something the user might want to turn on.
    public var screenText: [ScreenTextEntry]?

    /// What screen text capture cost, when it ran.
    ///
    /// Stored with the recording rather than only reported live, because the
    /// claim this feature rests on — that reading the screen is cheap enough to
    /// leave running through a meeting — is one the user should be able to check
    /// against their own meetings afterwards rather than take on trust.
    public var screenTextCost: ScreenTextCost?

    /// True when this recording watched the screen, whether or not it found
    /// anything to read.
    public var didCaptureScreenText: Bool { screenText != nil }

    /// Who was in the meeting, once their voices have been told apart.
    ///
    /// Optional for the same decoding reason as `captureProfile`. `nil` means
    /// nobody has listened for separate voices yet.
    public var people: [SessionPerson]?

    /// Who was invited, by the calendar event the recording was named after. Their names are
    /// likely to be said, and they are likely to be the voices in it.
    public var invited: [String]?

    /// An invented one, to try things on. It counts for nothing.
    public var isSample: Bool?

    /// Where the title came from.
    ///
    /// Exists so that automatic naming can never overwrite a name the user
    /// typed. Optional for the same decoding reason as `captureProfile`, and
    /// `nil` is treated as `.automatic`: every session that predates this field
    /// was named by the clock, so nothing is lost by re-deriving it, and a
    /// legacy session that the user *did* rename is protected by the fact that
    /// nothing ever re-derives a title after the recording has stopped.
    public var titleSource: TitleSource?

    /// True when the title is the user's own words and must be left alone.
    public var hasUserTitle: Bool { titleSource == .user }

    /// Set when this recording was copied in from another machine rather than
    /// made here.
    ///
    /// Optional for the same decoding reason as `captureProfile`, and `nil`
    /// carries the right meaning by itself: a session with no record of being
    /// imported was recorded by the app it is sitting in.
    ///
    /// It exists because an imported session is not quite the same object as a
    /// local one and the interface has to be able to say so. A Mac recording
    /// on a phone can legitimately show a two-sided speaker split that nothing
    /// recorded on that phone ever could; it may be missing audio tracks the
    /// original had; and re-transcribing it here would overwrite a transcript
    /// this device cannot reproduce. All three of those are questions of
    /// provenance, and provenance has to be written down rather than guessed
    /// at from the shape of the data.
    public var importRecord: ImportRecord?

    /// True when this recording came from somewhere else.
    public var isImported: Bool { importRecord != nil }

    /// Where an imported recording came from and what was left behind.
    public struct ImportRecord: Sendable, Codable, Equatable {
        public var importedAt: Date
        /// The source folder's name, which is the session's identifier and so
        /// is also how the user finds it again in Files.
        public var sourceName: String
        /// Capture paths the original had that this device did not copy.
        ///
        /// Recorded rather than inferred from the gap between `captureProfile`
        /// and `tracks`, because those two disagree for honest reasons too —
        /// a track can be missing because the Mac's audio was deleted — and
        /// "we chose not to bring this" and "this was already gone" are
        /// different things to tell someone looking for a missing recording.
        public var omittedTrackSources: [AudioSource]

        public init(importedAt: Date,
                    sourceName: String,
                    omittedTrackSources: [AudioSource] = []) {
            self.importedAt = importedAt
            self.sourceName = sourceName
            self.omittedTrackSources = omittedTrackSources
        }

        /// One sentence for the detail screen naming what is not here, or
        /// `nil` when the whole recording came across.
        public var omissionSummary: String? {
            guard !omittedTrackSources.isEmpty else { return nil }
            let names = omittedTrackSources.map { $0.displayName.lowercased() }.formatted()
            return "The \(names) track\(omittedTrackSources.count == 1 ? "" : "s") "
                 + "stayed on the Mac. What you play here is the mix of both sides, "
                 + "which is what the Mac plays too."
        }
    }

    public enum TitleSource: String, Sendable, Codable, Equatable, CaseIterable {
        /// Derived from the clock: "Recording Sep 9, 03:25".
        case automatic
        /// Taken from a calendar event covering the start of the recording.
        case calendar
        /// Typed by the user.
        case user
    }

    /// True only for recordings this app started on its own while Always
    /// Listening was armed. Deliberately not `origin != .manual`.
    public var isAlwaysListening: Bool { origin == .alwaysListening }

    public init(id: UUID = UUID(),
                title: String? = nil,
                createdAt: Date = Date(),
                duration: TimeInterval = 0,
                timeline: RecordingTimeline = RecordingTimeline(),
                tracks: [Track] = [],
                pauseCount: Int = 0,
                stopReasonDescription: String? = nil,
                timerLimit: TimeInterval? = nil,
                transcript: [TranscriptSegment] = [],
                captureProfile: CaptureProfile? = nil,
                interruptions: [Interruption]? = nil,
                origin: Origin? = nil,
                titleSource: TitleSource? = nil,
                markers: [Marker]? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.title = title ?? Session.defaultTitle(for: createdAt)
        self.duration = duration
        self.timeline = timeline
        self.tracks = tracks
        self.pauseCount = pauseCount
        self.stopReasonDescription = stopReasonDescription
        self.timerLimit = timerLimit
        self.transcript = transcript
        self.captureProfile = captureProfile
        self.interruptions = interruptions
        self.origin = origin
        // An explicit title with no stated source is the caller naming this
        // recording deliberately, which is exactly what must not be overwritten.
        self.titleSource = titleSource ?? (title == nil ? .automatic : .user)
        self.markers = markers
    }

    /// Who started the recording.
    public enum Origin: String, Sendable, Codable, Equatable, CaseIterable {
        /// The user pressed Record. Never touched by automatic deletion.
        case manual
        /// Always Listening heard someone talking and opened a conversation.
        case alwaysListening
        /// A watched conferencing app opened the microphone and this recording
        /// was started for it — either automatically or because the user
        /// accepted the offer.
        ///
        /// The distinction earns its keep in exactly one place: automatic
        /// stopping is allowed to end one of these and is not allowed to end a
        /// recording the user started themselves. Accepting an offer counts,
        /// because saying yes to "shall I record this meeting?" is agreeing
        /// that the meeting is what is being recorded.
        case meeting

        public var displayName: String {
            switch self {
            case .manual: "Recorded by you"
            case .alwaysListening: "Always Listening"
            case .meeting: "Recorded for a meeting"
            }
        }
    }

    /// What the recorder was set up to capture.
    public enum CaptureProfile: String, Sendable, Codable, Equatable, CaseIterable {
        /// Microphone, system audio and the mix of the two. The Mac default.
        case microphoneAndSystemAudio
        /// Microphone only, because the platform allows nothing else. Always
        /// the case on iOS.
        case microphoneOnly
        /// Microphone only because the user turned system audio off on a Mac
        /// that could have recorded it.
        case microphoneOnlyByChoice
        /// System audio only.
        case systemAudioOnly

        public var displayName: String {
            switch self {
            case .microphoneAndSystemAudio: "Microphone and system audio"
            case .microphoneOnly: "Microphone only"
            case .microphoneOnlyByChoice: "Microphone only (system audio turned off)"
            case .systemAudioOnly: "System audio only"
            }
        }

        /// True when the absence of a system-audio track is a platform limit
        /// rather than a setting, which is the difference between "you could
        /// turn this on" and "no app can do this".
        public var isPlatformLimited: Bool { self == .microphoneOnly }
    }

    /// One stretch where the system took capture away.
    public struct Interruption: Sendable, Codable, Equatable, Identifiable {
        /// Media time at which audio stopped arriving.
        public var startMediaTime: TimeInterval
        /// Media time at which it resumed. `nil` means the recording ended
        /// while still interrupted.
        public var endMediaTime: TimeInterval?
        /// What the system said took the input, in the words the user will see.
        public var reason: String

        public var id: String { "\(startMediaTime)-\(reason)" }

        /// Wall-clock seconds lost, when the interruption ended.
        public var duration: TimeInterval? {
            endMediaTime.map { max(0, $0 - startMediaTime) }
        }

        public init(startMediaTime: TimeInterval,
                    endMediaTime: TimeInterval? = nil,
                    reason: String) {
            self.startMediaTime = startMediaTime
            self.endMediaTime = endMediaTime
            self.reason = reason
        }
    }

    /// One stretch where the microphone was not written into the recording.
    ///
    /// System audio kept being recorded throughout — that is what separates
    /// this from `Interruption`, which is audio that was genuinely lost.
    public struct MicrophoneGap: Sendable, Codable, Equatable, Identifiable {
        /// Media time at which the microphone stopped being written.
        public var startMediaTime: TimeInterval
        /// Media time at which it resumed. `nil` means it was still off when
        /// the recording stopped.
        public var endMediaTime: TimeInterval?
        /// Why, in the words the user will see.
        public var reason: String

        public var id: String { "\(startMediaTime)-\(reason)" }

        public var duration: TimeInterval? {
            endMediaTime.map { max(0, $0 - startMediaTime) }
        }

        public init(startMediaTime: TimeInterval,
                    endMediaTime: TimeInterval? = nil,
                    reason: String) {
            self.startMediaTime = startMediaTime
            self.endMediaTime = endMediaTime
            self.reason = reason
        }
    }

    /// One sentence naming the stretches with no microphone in them, or `nil`.
    ///
    /// Deliberately worded as information rather than as a warning: unlike
    /// `interruptionSummary`, nothing here went wrong by default. The commonest
    /// cause is the user muting themselves, which is a thing they did on
    /// purpose and should not be told off for.
    public var microphoneGapSummary: String? {
        guard let microphoneGaps, !microphoneGaps.isEmpty else { return nil }
        let detail = microphoneGaps
            .map { gap in
                let end = gap.endMediaTime.map(formatDuration) ?? "the end"
                return "\(formatDuration(gap.startMediaTime))–\(end) (\(gap.reason))"
            }
            .joined(separator: ", ")
        let noun = microphoneGaps.count == 1 ? "stretch" : "stretches"
        return "No microphone for \(microphoneGaps.count) \(noun): \(detail). "
             + "System audio was recorded throughout."
    }

    /// The mix is what the user plays back; the per-source tracks are the
    /// safety net.
    public var primaryTrack: Track? {
        tracks.first { $0.source == .mixed } ?? tracks.first
    }

    public var totalByteCount: Int64 {
        tracks.reduce(0) { $0 + $1.byteCount }
    }

    /// One sentence naming the holes in the recording, or `nil` when there are
    /// none to name. Written for the interface and for the exported metadata,
    /// so a transcript with a gap in it comes with the reason attached.
    public var interruptionSummary: String? {
        guard let interruptions, !interruptions.isEmpty else { return nil }
        let lost = interruptions.compactMap(\.duration).reduce(0, +)
        let detail = interruptions
            .map { "\(formatDuration($0.startMediaTime)) (\($0.reason))" }
            .joined(separator: ", ")
        let noun = interruptions.count == 1 ? "interruption" : "interruptions"
        var sentence = "\(interruptions.count) \(noun) at \(detail)"
        if lost > 0 { sentence += "; about \(formatDuration(lost)) of audio is missing" }
        return sentence
    }

    /// Whether it still has the name that the clock gave it.
    public var isUnnamed: Bool {
        titleSource != .user && titleSource != .calendar && title.range(of: #"^(Recording|Conversation) \S+ \d{1,2}, \d{1,2}[:.]\d{2}$"#, options: .regularExpression) != nil
    }

    public static func defaultTitle(for date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MMM d, HH:mm"
        return "Recording \(f.string(from: date))"
    }

    /// One finished audio file belonging to a session.
    public struct Track: Sendable, Codable, Equatable, Identifiable {
        public var source: AudioSource
        public var fileName: String
        public var duration: TimeInterval
        public var sampleRate: Double
        public var channelCount: Int
        public var byteCount: Int64
        /// How many rolling segments were concatenated to produce this file.
        /// Greater than 1 proves segment stitching actually happened.
        public var segmentCount: Int

        public var id: String { fileName }

        public init(source: AudioSource,
                    fileName: String,
                    duration: TimeInterval,
                    sampleRate: Double,
                    channelCount: Int,
                    byteCount: Int64,
                    segmentCount: Int) {
            self.source = source
            self.fileName = fileName
            self.duration = duration
            self.sampleRate = sampleRate
            self.channelCount = channelCount
            self.byteCount = byteCount
            self.segmentCount = segmentCount
        }
    }
}

/// Filesystem layout for sessions: one directory per session under a `Scribe`
/// folder in the user's documents, holding `session.json` and the track files
/// it names.
///
/// `.documentDirectory` resolves differently on the two platforms and happens
/// to be the right answer on both, for opposite reasons. On macOS it is
/// `~/Documents/Scribe`: visible in Finder, covered by the user's normal
/// backups, and needing no entitlement beyond the app not being sandboxed. On
/// iOS every app is sandboxed and it resolves inside the container, which
/// would normally mean invisible — except that the iOS app sets
/// `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`, and those
/// two expose exactly this directory in Files and over USB. So the same code
/// yields a recording the user can get at without the app implementing any
/// transfer of its own.
///
/// The layout is identical on both, deliberately: a session folder copied off
/// a phone opens on the Mac.
public struct SessionStore: Sendable {
    public let root: URL

    /// Where the user asked recordings to be kept, as a path.
    ///
    /// Read straight from defaults rather than through `Settings`, which is
    /// main-actor bound while the store is built from several isolation
    /// domains. `Settings.recordingsDirectory` writes this same key.
    public static let recordingsDirectoryKey = "recordingsDirectory"

    /// The folder recordings live in when the user has not chosen one.
    public static var defaultRoot: URL {
        FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Scribe", isDirectory: true)
    }

    public init(root: URL? = nil) {
        self.root = root ?? SessionStore.configuredRoot()
    }

    /// The folder to record into right now.
    ///
    /// Falls back to the default when the chosen one cannot be written to,
    /// which is mostly the external disk that is not plugged in. That fallback
    /// is deliberate and not a silent one: a recording with nowhere to go is a
    /// meeting lost, which is far worse than a meeting saved in the second-best
    /// place, and `storageLocationProblem` puts it on screen.
    public static func configuredRoot(defaults: UserDefaults = .standard) -> URL {
        guard let path = defaults.string(forKey: recordingsDirectoryKey),
              !path.isEmpty else { return defaultRoot }
        let chosen = URL(fileURLWithPath: path, isDirectory: true)
        return isUsable(chosen) ? chosen : defaultRoot
    }

    /// Whether recordings can be written into this folder as things stand.
    ///
    /// A folder that does not exist yet is fine provided its parent does and is
    /// writable — that is the difference between a first run and a disk that
    /// has been unplugged, which look identical if you only check existence.
    public static func isUsable(_ url: URL) -> Bool {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            return isDirectory.boolValue && fm.isWritableFile(atPath: url.path)
        }
        let parent = url.deletingLastPathComponent()
        var parentIsDirectory: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &parentIsDirectory),
              parentIsDirectory.boolValue else { return false }
        return fm.isWritableFile(atPath: parent.path)
    }

    /// Set when the chosen folder is unreachable and recordings are going to
    /// the default instead, phrased for the person who has to act on it.
    public static func storageLocationProblem(defaults: UserDefaults = .standard) -> String? {
        guard let path = defaults.string(forKey: recordingsDirectoryKey),
              !path.isEmpty else { return nil }
        let chosen = URL(fileURLWithPath: path, isDirectory: true)
        guard !isUsable(chosen) else { return nil }
        return "Recordings are set to be saved in \(path), which cannot be "
             + "reached — the disk may be disconnected. New recordings are "
             + "being saved in \(defaultRoot.path(percentEncoded: false)) so "
             + "nothing is lost."
    }

    public func directory(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func metadataURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("session.json")
    }

    public func url(for track: Session.Track, in session: Session) -> URL {
        directory(for: session.id).appendingPathComponent(track.fileName)
    }

    /// File the UI should open on "Play" — the mix if present.
    public func playbackURL(for session: Session) -> URL? {
        session.primaryTrack.map { url(for: $0, in: session) }
    }

    public func createDirectory(for id: UUID) throws {
        try FileManager.default.createDirectory(at: directory(for: id),
                                                withIntermediateDirectories: true)
    }

    public func save(_ session: Session) throws {
        try createDirectory(for: session.id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(session)
        try data.write(to: metadataURL(for: session.id), options: .atomic)
    }

    /// A `session.json` that came from somewhere else, or `nil` if it is not one.
    public static func decode(_ data: Data) -> Session? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Session.self, from: data)
    }

    public func load(id: UUID) throws -> Session {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Session.self,
                                  from: Data(contentsOf: metadataURL(for: id)))
    }

    /// All sessions, newest first. Unreadable directories are skipped rather
    /// than failing the whole listing.
    public func loadAll() -> [Session] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root,
                                                        includingPropertiesForKeys: nil) else {
            return []
        }
        return entries
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
            .sideBySide { try? load(id: $0) }
            .compactMap(\.self)
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Writes a copy of a transcript that is about to be replaced, beside the
    /// recording it belongs to.
    ///
    /// Re-transcribing overwrites the only record of what was said in a
    /// meeting, and for the recordings this exists to repair it is currently
    /// the *only* record — the audio behind them is an evicted iCloud
    /// placeholder and the far-side-only transcript is what the user actually
    /// has. Replacing that with something better is right; replacing it with
    /// no way back is not a decision to make on somebody's behalf.
    ///
    /// Returns `nil` when there was nothing worth keeping, so a caller can tell
    /// "archived" from "no archive needed" without inspecting the folder.
    /// Throwing is deliberate: a failure to preserve the old transcript must
    /// stop the replacement rather than being swallowed.
    @discardableResult
    public func archiveTranscript(of session: Session,
                                  at date: Date = Date()) throws -> URL? {
        guard !session.transcript.isEmpty else { return nil }
        try createDirectory(for: session.id)
        let document = TranscriptExportDocument(
            export: .init(formatVersion: TranscriptExporter.jsonFormatVersion,
                          generator: "Scribe (superseded transcript)",
                          scriptPreference: .urduNastaliq),
            session: .init(id: session.id,
                           title: session.title,
                           createdAt: session.createdAt,
                           duration: session.duration,
                           tracks: session.tracks),
            segments: session.transcript)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        // The name has the time to a second, and two in one second are still two.
        var date = date, url = directory(for: session.id).appendingPathComponent(BulkTranscription.archiveFileName(at: date))
        while FileManager.default.fileExists(atPath: url.path) {
            date += 1
            url = directory(for: session.id).appendingPathComponent(BulkTranscription.archiveFileName(at: date))
        }
        try encoder.encode(document).write(to: url, options: .atomic)
        return url
    }

    /// Puts a new transcript in place of the old one, which is kept as a file first.
    ///
    /// Reads the session again, because making a transcript takes minutes and whatever
    /// was renamed or corrected meanwhile must not be undone by an older copy.
    public func replaceTranscript(of id: UUID, with segments: [TranscriptSegment]) throws -> Session {
        var session = try load(id: id)
        try archiveTranscript(of: session)
        session.transcript = segments
        try save(session)
        return session
    }

    /// Puts the transcript from before the last change back, and keeps the one there is now.
    ///
    /// - Returns: `nil` when there is none from before.
    public func putBackTranscript(of id: UUID) throws -> Session? {
        guard let last = archivedTranscriptURLs(for: id).last else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let before = try decoder.decode(TranscriptExportDocument.self, from: Data(contentsOf: last)).segments
        var session = try load(id: id)
        try archiveTranscript(of: session)
        session.transcript = before
        // Whoever speaks in it. An older one was made before voices were told apart.
        let speaking = Set(before.compactMap(\.speakerID))
        session.people = (session.people ?? []).filter { speaking.contains($0.id) }
        if session.people?.isEmpty == true { session.people = nil }
        try save(session)
        return session
    }

    /// Whether any of a recording's sound has been moved to iCloud. Only looks, and does not
    /// ask for it.
    public func soundIsInCloud(_ session: Session) -> Bool {
        session.tracks.contains { track in
            var facts = stat()
            return stat(url(for: track, in: session).path, &facts) == 0 && facts.st_flags & UInt32(SF_DATALESS) != 0
        }
    }

    /// Superseded transcripts kept beside a recording, newest last.
    public func archivedTranscriptURLs(for id: UUID) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: directory(for: id),
                                                        includingPropertiesForKeys: nil)
        else { return [] }
        return entries
            .filter { BulkTranscription.isArchiveFileName($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public func delete(id: UUID) throws {
        let folder = directory(for: id)
        // A file that is saved between emptying the folder and removing it makes the removal
        // fail, and a meeting that somebody deleted would still be there. Whoever is writing
        // has been told to stop, so a moment later there is nothing in the way.
        for _ in 0..<10 {
            do { return try FileManager.default.removeItem(at: folder) } catch {
                guard FileManager.default.fileExists(atPath: folder.path) else { throw error }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        try FileManager.default.removeItem(at: folder)
    }

    /// Bytes on disk for a session, for display in the session list.
    public func diskUsage(for id: UUID) -> Int64 {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: directory(for: id),
                                    includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
