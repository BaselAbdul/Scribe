import CryptoKit
import Foundation
import OSLog

/// One place in one transcript that matched a search.
public struct TranscriptSearchHit: Sendable, Equatable, Identifiable {
    public let sessionID: UUID
    public let sessionTitle: String
    public let sessionDate: Date
    /// Media-clock time, so jumping to it lands in the right place across
    /// pauses — the same clock the transcript and the markers use.
    public let mediaTime: TimeInterval
    /// The matching line, with a little either side of it. A result that shows
    /// only the matched words tells the user nothing they did not type.
    public let context: String
    /// Where the match sits inside `context`, so it can be highlighted without
    /// searching the string again in the view.
    public let matchRange: Range<String.Index>?
    public let speaker: Speaker
    /// Whether this line was spoken or read off the screen.
    ///
    /// Carried into the hit rather than left to the view to guess, because the
    /// two are answers to different questions. "When did we discuss the
    /// deadline?" and "where was the deadline written down?" are both things a
    /// user types into the same box, and a result that does not say which it
    /// found is a result they have to open to understand.
    public let kind: TranscriptIndex.LineKind
    /// Whether it sounds like what was typed without being spelled like it, which
    /// is how a word is found across Roman, Urdu and Hindi letters.
    public var isBySound = false

    public var id: String { "\(sessionID)-\(kind.rawValue)-\(mediaTime)" }
}

/// A small local index of transcript text, so search never reads a recording.
///
/// **The constraint this is built around.** The library lives in
/// `~/Documents/Scribe`, which is synced to iCloud, and the audio files are
/// evicted placeholders — `dataless`, downloaded on demand. A search that
/// walked the session folders would pull gigabytes back from iCloud and stall,
/// and it would do it the first time someone typed a word. So the index holds
/// transcript text only. Transcripts are a rounding error next to audio: this
/// user's entire corpus is about 60 kB of text against gigabytes of m4a.
///
/// The index is deliberately stored **outside** the recordings folder, in
/// Application Support. Putting it beside the recordings would sync a file that
/// is rewritten on every indexing pass, which is both wasteful and a good way
/// to produce sync conflicts on a file that is pure cache.
///
/// **Incremental, not a rescan.** Each session is fingerprinted by its
/// transcript, and a session whose fingerprint has not changed is skipped
/// without re-reading it. Losing the index entirely is harmless — it rebuilds
/// from the sessions already in memory.
public struct TranscriptIndex: Sendable, Codable, Equatable {

    /// Bumped when the stored shape changes, so an old index is discarded
    /// rather than misread.
    ///
    /// 2 since screen text joined the index. Bumping it rather than relying on
    /// `Line.kind` decoding to a default is what makes existing indexes rebuild:
    /// a version-1 index is complete for speech and missing every line of screen
    /// text, and silently searching it would report "no results" for a term that
    /// is on a slide.
    ///
    /// 3 since the fingerprint became stable. Every fingerprint stored before it
    /// was hashed with a per-launch seed and can never match again.
    ///
    /// 4 since lines carry how their words sound.
    public static let formatVersion = 4

    public struct Entry: Sendable, Codable, Equatable {
        public var sessionID: UUID
        public var title: String
        public var createdAt: Date
        /// Changes whenever the transcript or the screen text does, and only then.
        public var fingerprint: String
        public var lines: [Line]
    }

    /// Where an indexed line came from.
    public enum LineKind: String, Sendable, Codable, Equatable, CaseIterable {
        /// Somebody said it.
        case speech
        /// It was on the screen.
        case screen

        public var displayName: String {
            switch self {
            case .speech: "Spoken"
            case .screen: "On screen"
            }
        }

        public var symbolName: String {
            switch self {
            case .speech: "waveform"
            case .screen: "text.viewfinder"
            }
        }
    }

    public struct Line: Sendable, Codable, Equatable {
        public var text: String
        public var mediaTime: TimeInterval
        public var speaker: Speaker
        /// Defaults to `.speech` on decode so a line written before screen text
        /// existed reads correctly. The format version above is what actually
        /// forces those indexes to be rebuilt.
        public var kind: LineKind = .speech
        /// Where the text was read from, for a screen line. `nil` for speech.
        public var source: String?
        /// The `SoundSkeleton` of each word long enough to have a useful one.
        /// Worked out once here, because working it out for a whole library on
        /// every keystroke is what would make search slow.
        public var sounds: [String]

        public init(text: String,
                    mediaTime: TimeInterval,
                    speaker: Speaker,
                    kind: LineKind = .speech,
                    source: String? = nil) {
            self.text = text
            self.mediaTime = mediaTime
            self.speaker = speaker
            self.kind = kind
            self.source = source
            sounds = Self.sounds(of: text)
        }

        /// Shorter than this and a third of the language sounds the same.
        static let shortestSound = 3

        static func sounds(of text: String) -> [String] {
            text.split { !$0.unicodeScalars.contains { $0.properties.isAlphabetic } }
                .map { SoundSkeleton.wordKey(String($0)) }.filter { $0.count >= shortestSound }
        }

        private enum CodingKeys: String, CodingKey {
            case text, mediaTime, speaker, kind, source, sounds
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decode(String.self, forKey: .text)
            mediaTime = try c.decode(TimeInterval.self, forKey: .mediaTime)
            speaker = try c.decode(Speaker.self, forKey: .speaker)
            kind = try c.decodeIfPresent(LineKind.self, forKey: .kind) ?? .speech
            source = try c.decodeIfPresent(String.self, forKey: .source)
            sounds = try c.decodeIfPresent([String].self, forKey: .sounds) ?? Self.sounds(of: text)
        }
    }

    public var formatVersion: Int = TranscriptIndex.formatVersion
    public var entries: [UUID: Entry] = [:]

    public init() {}

    public var lineCount: Int { entries.values.reduce(0) { $0 + $1.lines.count } }
    public var sessionCount: Int { entries.count }

    // MARK: Building

    /// What identifies a session's indexable content, cheaply.
    ///
    /// Segment count plus a hash of the text and the times. The count alone is
    /// not enough — re-transcribing can produce the same number of different
    /// segments, which is exactly what the bulk repair does — and hashing the
    /// text alone would miss a retimed transcript.
    ///
    /// Screen text is folded in for the same reason it is indexed at all: a
    /// recording whose screen text arrives after its transcript has to be
    /// noticed as changed, or the slides never become searchable.
    ///
    /// A real digest rather than `Hasher`, because this value is written to disk
    /// and compared by a later launch. `Hasher` is seeded per process, so every
    /// launch saw every recording as changed and rebuilt the whole index.
    public static func fingerprint(of segments: [TranscriptSegment],
                                   screenText: [ScreenTextEntry] = []) -> String {
        // Straight into bytes. Made from strings, this took three quarters of the time that it
        // took to open a page. What comes out is on disk in every library and may not change.
        var content: [UInt8] = []
        content.reserveCapacity(segments.reduce(0) { $0 + $1.text.utf8.count + 14 })
        func add(_ text: String, _ time: TimeInterval) {
            content.append(contentsOf: text.utf8)
            content.append(0x1F)
            stamp(time, into: &content)
            content.append(0x1E)
        }
        for segment in segments { add(segment.text, segment.startMediaTime) }
        for entry in screenText { add(entry.text, entry.mediaTime) }
        let digest = SHA256.hash(data: content).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
        return "\(segments.count)-\(screenText.count)-\(digest)"
    }

    /// A time spelled the same way every time, whatever the locale.
    private static func stamp(_ time: TimeInterval, into content: inout [UInt8]) {
        // Exactly half a thousandth is rounded in another way by C than by Foundation, which
        // made every fingerprint there is.
        let thousandths = abs(time) * 1_000, half = thousandths - thousandths.rounded(.down) - 0.5
        guard time.isFinite, abs(half) > 1e-4 else {
            content.append(contentsOf: String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), time).utf8)
            return
        }
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 400) { space in
            let count = withVaList([time]) { vsnprintf(space.baseAddress, space.count, "%.3f", $0) }
            // A point, whatever a library in this process may have told C about the country.
            for index in 0..<max(0, min(Int(count), space.count - 1)) { content.append(space[index] == 0x2C ? 0x2E : UInt8(bitPattern: space[index])) }
        }
    }

    /// Everything about a session that is worth indexing.
    static func indexable(_ session: Session) -> (segments: [TranscriptSegment],
                                                  screenText: [ScreenTextEntry]) {
        (session.transcript, session.screenText ?? [])
    }

    /// Whether this session needs re-indexing. The whole basis of doing this
    /// incrementally.
    public func isStale(_ session: Session) -> Bool {
        let (segments, screenText) = Self.indexable(session)
        guard let entry = entries[session.id] else {
            // A session with nothing to index is not stale, it is absent on
            // purpose. Measured against the real library, treating it as stale
            // reported 23 of 47 sessions as changed on every single pass —
            // which is not wrong in its output, but it is a rescan wearing the
            // word "incremental", and it would have rewritten the index file
            // every time the user typed a letter.
            return !segments.isEmpty || !screenText.isEmpty
        }
        if entry.title != session.title { return true }
        return entry.fingerprint != Self.fingerprint(of: segments, screenText: screenText)
    }

    /// Brings one session into the index.
    ///
    /// A session with nothing to index is *removed* rather than stored empty, so
    /// that a recording whose transcript is later deleted stops being findable.
    public mutating func update(_ session: Session) {
        let (segments, screenText) = Self.indexable(session)
        guard !segments.isEmpty || !screenText.isEmpty else {
            entries[session.id] = nil
            return
        }
        let attribution = SpeakerAttribution(session: session, segments: segments)
        var lines = segments.map {
            Line(text: $0.text,
                 mediaTime: $0.startMediaTime,
                 speaker: attribution.speaker(for: $0))
        }
        // One index line per recognised line rather than one per entry. A slide
        // is a dozen unrelated statements and indexing it as a single blob would
        // require every search term to appear somewhere on the same slide, which
        // is the wrong conjunction: searching "deadline November" would match a
        // slide with a deadline and an unrelated November in the footer.
        for entry in screenText {
            for text in entry.lines where !text.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.append(Line(text: text,
                                  mediaTime: entry.mediaTime,
                                  // Screen text has no speaker. Nobody said it.
                                  speaker: .unattributed,
                                  kind: .screen,
                                  source: entry.sourceDescription))
            }
        }
        // Sorted so `context(around:)` shows a screen line's real neighbours in
        // time, which for a slide is usually the speech that introduced it.
        lines.sort { $0.mediaTime < $1.mediaTime }

        entries[session.id] = Entry(
            sessionID: session.id,
            title: session.title,
            createdAt: session.createdAt,
            fingerprint: Self.fingerprint(of: segments, screenText: screenText),
            lines: lines)
    }

    /// Drops sessions that are no longer on disk, so a deleted recording stops
    /// appearing in results.
    public mutating func prune(keeping ids: Set<UUID>) {
        entries = entries.filter { ids.contains($0.key) }
    }

    /// Indexes everything stale and prunes what has gone. Returns how many
    /// sessions were touched, which is what makes "indexing did nothing" and
    /// "indexing is broken" distinguishable.
    @discardableResult
    public mutating func rebuild(from sessions: [Session]) -> Int {
        var changed = 0
        for session in sessions where isStale(session) {
            update(session)
            changed += 1
        }
        let live = Set(sessions.map(\.id))
        if entries.keys.contains(where: { !live.contains($0) }) {
            prune(keeping: live)
            changed += 1
        }
        return changed
    }

    // MARK: Searching

    /// Matches, best first.
    ///
    /// Deliberately simple: every whitespace-separated term must appear in the
    /// line, case- and diacritic-insensitively. Not stemmed and not fuzzy,
    /// because a transcript is already an approximation of what was said and
    /// stacking a second approximation on top of it produces results the user
    /// cannot account for.
    ///
    /// One exception, listed after everything spelled as typed: a word that sounds
    /// the same in another alphabet. The recogniser chooses between Roman, Urdu and
    /// Hindi letters as it goes, so the spelling is not something the user can know.
    public func search(_ query: String, limit: Int = 200) -> [TranscriptSearchHit] {
        let terms = query
            .split(whereSeparator: \.isWhitespace)
            .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive],
                              locale: nil) }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }

        let sounds = terms.map { term in
            let sound = SoundSkeleton.wordKey(term)
            return sound.count >= Line.shortestSound ? sound : nil
        }

        var hits: [TranscriptSearchHit] = []
        for entry in entries.values {
            for (offset, line) in entry.lines.enumerated() {
                let folded = line.text.folding(
                    options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                let isSpelled = terms.allSatisfy { folded.contains($0) }
                guard isSpelled || zip(terms, sounds).allSatisfy({ term, sound in
                    folded.contains(term) || sound.map(line.sounds.contains) == true
                }) else { continue }
                let context = Self.context(around: offset, in: entry.lines)
                hits.append(TranscriptSearchHit(
                    sessionID: entry.sessionID,
                    sessionTitle: entry.title,
                    sessionDate: entry.createdAt,
                    mediaTime: line.mediaTime,
                    context: context,
                    matchRange: Self.range(of: terms[0], in: context)
                        ?? sounds[0].flatMap { Self.range(ofSound: $0, in: context) },
                    speaker: line.speaker,
                    kind: line.kind,
                    isBySound: !isSpelled))
            }
        }
        // Newest first. "When did we discuss the deadline?" is nearly always
        // about the most recent time it came up.
        return Array(hits
            .sorted {
                $0.isBySound != $1.isBySound ? $1.isBySound
                    : ($0.sessionDate, $0.mediaTime) > ($1.sessionDate, $1.mediaTime)
            }
            .prefix(limit))
    }

    /// The transcript around a moment, for reading a hit in place.
    ///
    /// Served from the index rather than by loading the session, so following
    /// up a search result stays as free of the audio files as the search was.
    public func passage(in sessionID: UUID,
                        around mediaTime: TimeInterval,
                        radius: Int = 4) -> [Line] {
        guard let entry = entries[sessionID],
              let centre = entry.lines.firstIndex(where: { $0.mediaTime == mediaTime })
        else { return [] }
        let lower = max(0, centre - radius)
        let upper = min(entry.lines.count - 1, centre + radius)
        return Array(entry.lines[lower...upper])
    }

    /// The matching line plus its neighbours.
    ///
    /// Segments are short — often three or four words — so a hit shown alone is
    /// unreadable. One line either side is enough to recognise the moment
    /// without turning the results list into the transcript.
    static func context(around offset: Int, in lines: [Line]) -> String {
        let lower = max(0, offset - 1)
        let upper = min(lines.count - 1, offset + 1)
        return lines[lower...upper]
            .map(\.text)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func range(ofSound sound: String, in context: String) -> Range<String.Index>? {
        context.split { !$0.unicodeScalars.contains { $0.properties.isAlphabetic } }
            .first { SoundSkeleton.wordKey(String($0)) == sound }
            .map { $0.startIndex..<$0.endIndex }
    }

    static func range(of term: String, in context: String) -> Range<String.Index>? {
        context.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
    }
}

/// Where the index lives, and how it survives being corrupted.
///
/// Every failure here is non-fatal by construction: the index is a cache of
/// something already on disk, so the correct response to any problem reading it
/// is to start again with an empty one rather than to report an error the user
/// can do nothing about.
public struct TranscriptIndexStore: Sendable {

    private let log = Logger(subsystem: "com.scribe.core", category: "transcript-index")
    public let url: URL

    /// Defaults to Application Support, *not* the recordings folder — that one
    /// is synced to iCloud and this file is pure cache, rewritten on every
    /// indexing pass.
    public init(url: URL? = nil) {
        if let url {
            self.url = url
        } else {
            let base = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.url = base
                .appendingPathComponent("Scribe", isDirectory: true)
                .appendingPathComponent("transcript-index.json")
        }
    }

    public func load() -> TranscriptIndex {
        guard let data = try? Data(contentsOf: url) else { return TranscriptIndex() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let index = try decoder.decode(TranscriptIndex.self, from: data)
            if index.formatVersion == TranscriptIndex.formatVersion { return index }
            log.notice("transcript index is of version \(index.formatVersion, privacy: .public) and not \(TranscriptIndex.formatVersion, privacy: .public); making it again")
        } catch {
            // Says where, and never what was there.
            let place = switch error { case DecodingError.dataCorrupted(let c), DecodingError.keyNotFound(_, let c), DecodingError.typeMismatch(_, let c), DecodingError.valueNotFound(_, let c): c.codingPath.suffix(2).map(\.stringValue).joined(separator: "."); default: "?" }
            log.error("transcript index of \(data.count, privacy: .public) bytes cannot be read, at \(place, privacy: .public): \(String(describing: type(of: error)), privacy: .public); making it again")
        }
        return TranscriptIndex()
    }

    public func save(_ index: TranscriptIndex) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(index).write(to: url, options: .atomic)
        } catch {
            log.error("could not write the transcript index: \(error.localizedDescription, privacy: .public)")
        }
    }
}
