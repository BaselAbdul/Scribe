import Foundation

/// Formats a finished transcript can be written out as.
public enum TranscriptExportFormat: String, Sendable, Codable, CaseIterable {
    case plainText
    case markdown
    case json
    case srt
    case webVTT

    public var fileExtension: String {
        switch self {
        case .plainText: "txt"
        case .markdown: "md"
        case .json: "json"
        case .srt: "srt"
        case .webVTT: "vtt"
        }
    }

    public var displayName: String {
        switch self {
        case .plainText: "Plain Text"
        case .markdown: "Markdown"
        case .json: "JSON"
        case .srt: "SubRip (SRT)"
        case .webVTT: "WebVTT"
        }
    }

    /// Type to hand `NSSavePanel`. Neither SubRip nor WebVTT has an identifier
    /// declared by the system, and inventing one makes the panel refuse the
    /// file name it was given; both are plain text whose extension carries the
    /// distinction.
    public var utTypeIdentifier: String {
        switch self {
        case .plainText, .srt, .webVTT: "public.plain-text"
        case .markdown: "net.daringfireball.markdown"
        case .json: "public.json"
        }
    }
}

public enum TranscriptExportError: Error, Sendable, Equatable {
    /// Something already occupies the export destination and is not a folder.
    case destinationIsNotADirectory(URL)
}

/// Shape of the JSON export.
///
/// Declared as a type rather than assembled ad hoc so that the export is
/// symmetrical: anything Scribe writes it can also read back, and the test
/// suite can assert the round trip instead of pattern-matching on text.
public struct TranscriptExportDocument: Sendable, Codable, Equatable {

    public struct Header: Sendable, Codable, Equatable {
        /// Bumped when the shape below changes incompatibly, so a reader can
        /// reject a file it does not understand rather than half-decode it.
        public var formatVersion: Int
        public var generator: String
        /// Kept because it decided how unresolved Hindustani was labelled,
        /// which cannot be recovered from the labels afterwards.
        public var scriptPreference: ScriptPreference

        public init(formatVersion: Int, generator: String, scriptPreference: ScriptPreference) {
            self.formatVersion = formatVersion
            self.generator = generator
            self.scriptPreference = scriptPreference
        }
    }

    public struct SessionMetadata: Sendable, Codable, Equatable {
        public var id: UUID
        public var title: String
        public var createdAt: Date
        public var duration: TimeInterval
        public var tracks: [Session.Track]

        public init(id: UUID,
                    title: String,
                    createdAt: Date,
                    duration: TimeInterval,
                    tracks: [Session.Track]) {
            self.id = id
            self.title = title
            self.createdAt = createdAt
            self.duration = duration
            self.tracks = tracks
        }
    }

    public var export: Header
    public var session: SessionMetadata
    public var segments: [TranscriptSegment]

    public init(export: Header, session: SessionMetadata, segments: [TranscriptSegment]) {
        self.export = export
        self.session = session
        self.segments = segments
    }
}

/// Renders a transcript to the formats the user can save or share.
///
/// Pure over its inputs — no clock, no filesystem except in `write`, no main
/// actor — so the same segments always produce the same bytes and the whole
/// thing can run off a background task while the UI stays responsive.
public struct TranscriptExporter: Sendable {

    /// Tie-break for segments the router left as unresolved Hindustani.
    public let scriptPreference: ScriptPreference

    public init(scriptPreference: ScriptPreference = .urduNastaliq) {
        self.scriptPreference = scriptPreference
    }

    /// Version of the JSON shape, exposed so an importer can compare.
    public static let jsonFormatVersion = 1

    /// Shortest cue a subtitle format will emit, in seconds.
    ///
    /// A finalised segment can legitimately have `endMediaTime == startMediaTime`
    /// when whisper returns a single-token utterance, and a cue whose two
    /// timecodes are identical is either dropped or divided by zero by players
    /// computing a progress fraction. Widening to a readable minimum loses
    /// nothing: the audio is the source of truth, the cue is a label on it.
    public static let minimumCueDuration: TimeInterval = 0.5

    // MARK: Rendering

    public func render(_ segments: [TranscriptSegment],
                       session: Session,
                       format: TranscriptExportFormat) throws -> Data {
        switch format {
        case .plainText:
            return utf8(plainText(segments))
        case .markdown:
            return utf8(markdown(segments, session: session))
        case .json:
            return try json(segments, session: session)
        case .srt:
            return utf8(subRip(segments))
        case .webVTT:
            return utf8(webVTT(segments, session: session))
        }
    }

    /// UTF-8 with no byte-order mark. `String.utf8` cannot emit one, which is
    /// the point: a BOM makes an SRT file's first cue index unparseable and
    /// shows up as a stray glyph at the head of the Markdown title.
    private func utf8(_ string: String) -> Data { Data(string.utf8) }

    // MARK: Plain text

    /// Just the words. No timestamps and no badges: this is the format people
    /// paste into a message or feed to another tool, so it carries no
    /// directional isolates unless a paragraph genuinely needs one to be
    /// readable — see `Bidi.rightToLeftParagraph`.
    private func plainText(_ segments: [TranscriptSegment]) -> String {
        var paragraphs: [String] = []
        var current: [String] = []
        var currentKey: ParagraphKey?

        func flush() {
            guard !current.isEmpty else { return }
            paragraphs.append(Bidi.rightToLeftParagraph(current.joined(separator: " ")))
            current = []
        }

        for segment in speakable(segments) {
            let key = ParagraphKey(language: label(for: segment), source: segment.source)
            if key != currentKey { flush() }
            currentKey = key
            current.append(segment.text.trimmed)
        }
        flush()

        guard !paragraphs.isEmpty else { return "" }
        return paragraphs.joined(separator: "\n\n") + "\n"
    }

    private struct ParagraphKey: Equatable {
        var language: TranscriptLanguage?
        var source: AudioSource
    }

    // MARK: Markdown

    private func markdown(_ segments: [TranscriptSegment], session: Session) -> String {
        let rendered = speakable(segments)
        // Derived once for the whole render rather than per line: it is a scan
        // of every segment, and the answer is a property of the recording.
        let attribution = SpeakerAttribution(session: session, segments: segments)
        var lines: [String] = []

        lines.append(Bidi.leftToRightLine("# " + Bidi.run(session.title.collapsedWhitespace)))
        lines.append("")
        lines.append("- Recorded: \(Self.metadataDateFormatter.string(from: session.createdAt))")
        lines.append("- Duration: \(formatDuration(session.duration))")
        lines.append("- Segments: \(rendered.count)\(languageBreakdown(rendered))")
        lines.append("")

        var sawAmbiguous = false
        for segment in rendered {
            let stamp = Self.mediaTimestamp(segment.startMediaTime)
            let prefix = "**[\(stamp)]** *(\(badge(for: segment, attribution: attribution)))*"
            let marker = segment.isLanguageAmbiguous ? Self.ambiguityFootnoteMarker : ""
            sawAmbiguous = sawAmbiguous || segment.isLanguageAmbiguous
            if segment.isRightToLeft {
                // Three isolates, each doing a different job. See `Bidi` for
                // what was measured.
                //
                //  * Around the prefix, so the brackets and asterisks cannot be
                //    absorbed by the Urdu and rendered inside out.
                //  * Around the speech, so an English word inside an Urdu
                //    sentence cannot split it into two runs that then get
                //    reordered around it.
                //  * Around the line, so the two of them stay in *this* order
                //    rather than in whichever order the reader's editor
                //    happens to resolve the line to.
                lines.append(Bidi.leftToRightRun(
                    Bidi.leftToRightRun(prefix)
                    + " "
                    + Bidi.rightToLeftRun(segment.text.trimmed)
                    + marker))
            } else {
                lines.append(prefix + " " + segment.text.trimmed + marker)
            }
            lines.append("")
        }

        if sawAmbiguous {
            lines.append("\(Self.ambiguityFootnoteMarker): Urdu and Hindi are the same "
                         + "spoken language written in different registers, so the tag on "
                         + "these segments was a coin flip rather than a confident "
                         + "identification. The text itself is unaffected.")
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    private static let ambiguityFootnoteMarker = "[^hindustani]"

    /// Fixed, POSIX, and not localised: an export is a file that gets diffed
    /// and mailed around, so it must not change shape with the reader's region.
    private static let metadataDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// The parenthesised tag after the timestamp.
    ///
    /// Says who over where the audio came from, when the recording can support
    /// "who". The capture path is what Scribe knows; the speaker is what the
    /// reader — and the model at the other end of a hand-off — actually wants,
    /// and on a call the two are the same fact stated usefully rather than
    /// mechanically. Where the sides cannot be told apart the tag falls back to
    /// the capture path, because "Unattributed" on every line of a mixed
    /// transcript is a column of noise; the briefing says why instead.
    private func badge(for segment: TranscriptSegment,
                       attribution: SpeakerAttribution) -> String {
        let who = attribution.speaker(for: segment)
        let provenance = who == .unattributed ? segment.source.displayName : who.promptLabel
        guard let language = label(for: segment) else { return provenance }
        return "\(language.badgeLabel) · \(provenance)"
    }

    /// `" (Urdu 2, English 1)"`, ordered by the enum rather than by count so
    /// two exports of the same transcript are byte-identical.
    private func languageBreakdown(_ segments: [TranscriptSegment]) -> String {
        guard !segments.isEmpty else { return "" }
        var counts: [TranscriptLanguage: Int] = [:]
        var untagged = 0
        for segment in segments {
            if let language = label(for: segment) {
                counts[language, default: 0] += 1
            } else {
                untagged += 1
            }
        }
        var parts = TranscriptLanguage.allCases.compactMap { language -> String? in
            guard let count = counts[language] else { return nil }
            return "\(language.displayName) \(count)"
        }
        if untagged > 0 { parts.append("Untagged \(untagged)") }
        guard !parts.isEmpty else { return "" }
        return " (" + parts.joined(separator: ", ") + ")"
    }

    // MARK: JSON

    private func json(_ segments: [TranscriptSegment], session: Session) throws -> Data {
        let document = TranscriptExportDocument(
            export: .init(formatVersion: Self.jsonFormatVersion,
                          generator: "Scribe",
                          scriptPreference: scriptPreference),
            session: .init(id: session.id,
                           title: session.title,
                           createdAt: session.createdAt,
                           duration: session.duration,
                           tracks: session.tracks),
            // Full fidelity: unlike the readable formats this keeps blank and
            // non-final segments, because it is the archival copy.
            segments: ordered(segments))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    /// Decoder configured to match `json(_:session:)`, so callers do not have
    /// to rediscover the date strategy to read a file back.
    public static func jsonDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: SubRip

    private func subRip(_ segments: [TranscriptSegment]) -> String {
        var out = ""
        for (index, segment) in speakable(segments).enumerated() {
            let (start, end) = Self.cueBounds(for: segment)
            out += "\(index + 1)\n"
            out += "\(Self.subRipTime(start)) --> \(Self.subRipTime(end))\n"
            out += "\(cuePayload(segment))\n\n"
        }
        return out
    }

    /// The text of one cue.
    ///
    /// SubRip has no direction mechanism at all and WebVTT's is derived from
    /// the cue text itself, so in both formats the payload is the only place
    /// direction can be expressed. Pure Nastaliq needs nothing: its first
    /// strong character is right-to-left, so every player resolves it
    /// correctly. A cue that mixes scripts is the problem — measured with
    /// CoreText in `Scripts/inspect-bidi.swift`, an Urdu sentence with an
    /// English word in it renders in two different orders depending on the
    /// player's base direction, and one of them is wrong. Isolating the whole
    /// payload pins it to the Urdu reading either way.
    ///
    /// Deliberately not applied to every right-to-left cue: control characters
    /// in a subtitle payload are a real compatibility risk in older players,
    /// so they are spent only where they buy something.
    private func cuePayload(_ segment: TranscriptSegment) -> String {
        let text = segment.text.singleLine
        guard Self.isMixedDirection(text) else { return text }
        return Bidi.rightToLeftRun(text)
    }

    /// True when the text contains both a right-to-left script and Latin
    /// letters, i.e. when its reading order depends on the base direction that
    /// whoever opens the file happens to be using.
    static func isMixedDirection(_ text: String) -> Bool {
        guard TextScript.classify(text).isRightToLeft else { return false }
        return (TextScript.fraction(of: .latin, in: text) ?? 0) > 0
    }

    // MARK: WebVTT

    private func webVTT(_ segments: [TranscriptSegment], session: Session) -> String {
        var out = "WEBVTT\n\n"

        // A NOTE rather than trailing text on the WEBVTT line, because the
        // title is user-supplied and the header line has to stay free of
        // `-->`, which would otherwise be read as a timing line.
        let title = session.title.singleLine.replacingOccurrences(of: "-->", with: "->")
        if !title.isEmpty { out += "NOTE \(title)\n\n" }

        for (index, segment) in speakable(segments).enumerated() {
            let (start, end) = Self.cueBounds(for: segment)
            let identifier = label(for: segment).map { "\(index + 1)-\($0.whisperCode)" }
                ?? "\(index + 1)"
            // No `direction:` cue setting here, despite it reading well.
            //
            // WebVTT defines exactly six cue settings — vertical, line,
            // position, size, align and region — and a parser is required to
            // ignore anything else. An earlier version of this file wrote
            // `direction:rtl` and it was inert in every player: it looked like
            // right-to-left support and was not. The spec derives a cue's
            // direction from the cue *text*, so that is where it now goes; see
            // `cuePayload`.
            out += "\(identifier)\n"
            out += "\(Self.webVTTTime(start)) --> \(Self.webVTTTime(end))\n"
            out += "\(cuePayload(segment))\n\n"
        }
        return out
    }

    // MARK: File naming

    /// A name safe to hand to the filesystem and to a save panel.
    ///
    /// Titles reach here straight from a text field, so this has to survive
    /// path separators, a leading `..`, a title made entirely of punctuation
    /// and a title made entirely of Nastaliq.
    public func suggestedFileName(for session: Session,
                                  format: TranscriptExportFormat) -> String {
        let base = Self.sanitizedBaseName(session.title,
                                          reservingBytes: format.fileExtension.utf8.count + 1)
        return "\(base).\(format.fileExtension)"
    }

    /// The sanitising half of `suggestedFileName(for:format:)`, without an
    /// extension.
    ///
    /// Exposed because the audio and combined exports need the same
    /// filesystem-safe stem for a folder name and for files whose extension
    /// this type knows nothing about, and a second implementation of the
    /// Nastaliq byte-truncation rule would be a second thing to get wrong.
    /// `reservingBytes` is what will be appended afterwards — an extension, or
    /// a suffix like `" (Microphone).m4a"`.
    public static func sanitizedBaseName(_ title: String, reservingBytes: Int = 0) -> String {
        // Separators become a space rather than being deleted, so `a/b` stays
        // two words instead of silently becoming `ab`; a tab or newline pasted
        // into the title field is whitespace and collapses the same way.
        // Everything the filesystem or a save panel would choke on is dropped.
        var scalars = String.UnicodeScalarView()
        for scalar in title.unicodeScalars {
            if nameSeparators.contains(scalar) || scalar.properties.isWhitespace {
                scalars.append(" ")
            } else if nameForbidden.contains(scalar)
                        || CharacterSet.controlCharacters.contains(scalar)
                        || CharacterSet.illegalCharacters.contains(scalar) {
                continue
            } else {
                scalars.append(scalar)
            }
        }

        // Both ends: a leading dot hides the file, a trailing dot or space is
        // silently dropped by some filesystems and breaks a later lookup.
        var name = String(scalars).collapsedWhitespace
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        if name.isEmpty { name = "Transcript" }
        return truncatedToFilesystemLimit(name, reserving: reservingBytes)
    }

    private static let nameSeparators = Set<Unicode.Scalar>("/\\:".unicodeScalars)
    private static let nameForbidden = Set<Unicode.Scalar>("*?\"<>|".unicodeScalars)

    /// APFS and HFS+ both cap a component at 255 UTF-8 bytes, and Nastaliq
    /// costs two bytes a letter, so a title has to be measured in bytes rather
    /// than characters. Truncation is by `Character` so a grapheme cluster is
    /// never cut in half.
    private static func truncatedToFilesystemLimit(_ name: String, reserving: Int) -> String {
        let limit = 255 - reserving
        guard name.utf8.count > limit else { return name }
        var truncated = ""
        var bytes = 0
        for character in name {
            let width = String(character).utf8.count
            if bytes + width > limit { break }
            truncated.append(character)
            bytes += width
        }
        return truncated.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    // MARK: Writing

    /// Writes the rendered transcript into `directory`, returning the file.
    public func write(_ segments: [TranscriptSegment],
                      session: Session,
                      format: TranscriptExportFormat,
                      to directory: URL) throws -> URL {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw TranscriptExportError.destinationIsNotADirectory(directory)
            }
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let url = directory.appendingPathComponent(suggestedFileName(for: session, format: format))
        let data = try render(segments, session: session, format: format)
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: Segment preparation

    /// Segments in playback order.
    ///
    /// Sorted here rather than trusted from the caller: the transcript array is
    /// appended to as engines finish, and whisper's retroactive native-script
    /// pass can land a corrected segment after later ones. Ties fall back to
    /// input order because `sorted(by:)` is not stable, and an unstable sort
    /// would make two exports of the same transcript differ.
    private func ordered(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        segments.enumerated()
            .sorted { ($0.element.startMediaTime, $0.offset) < ($1.element.startMediaTime, $1.offset) }
            .map(\.element)
    }

    /// Ordered, minus anything with no words in it. A blank segment is a
    /// silence the recogniser emitted; in a cue format it is a malformed cue
    /// and in a readable format it is a gap the reader has to interpret.
    private func speakable(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        ordered(segments).filter { !$0.text.trimmed.isEmpty }
    }

    /// The language to label a segment with.
    ///
    /// `.hindustani` is a router-internal state that should never be persisted,
    /// but an export cannot refuse to render one. The script actually written
    /// resolves it, and the user's preference breaks the tie when the text is
    /// still romanized and so says nothing either way.
    private func label(for segment: TranscriptSegment) -> TranscriptLanguage? {
        guard let language = segment.language else { return nil }
        guard language == .hindustani else { return language }
        switch segment.script {
        case .arabic: return .urdu
        case .devanagari: return .hindi
        case .latin, .mixed, .unknown: return scriptPreference.fallbackLanguage
        }
    }

    // MARK: Timecodes

    /// `MM:SS`, widening to `H:MM:SS` only once there is an hour to show.
    ///
    /// Not `formatDuration`, which drops the leading zero on minutes: these are
    /// read as a column down the left of the transcript and have to align.
    public static func mediaTimestamp(_ seconds: TimeInterval) -> String {
        let total = Int(clamped(seconds).rounded(.down))
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                     : String(format: "%02d:%02d", m, s)
    }

    public static func subRipTime(_ seconds: TimeInterval) -> String {
        timecode(seconds, decimalSeparator: ",")
    }

    public static func webVTTTime(_ seconds: TimeInterval) -> String {
        timecode(seconds, decimalSeparator: ".")
    }

    /// `HH:MM:SS<sep>mmm`.
    ///
    /// Rounded to whole milliseconds once, up front, rather than formatting the
    /// seconds and the fraction from the same Double independently: the latter
    /// prints 0.9999 s as `00:00:00,1000`.
    private static func timecode(_ seconds: TimeInterval, decimalSeparator: String) -> String {
        let totalMilliseconds = Int((clamped(seconds) * 1000).rounded())
        let ms = totalMilliseconds % 1000
        let totalSeconds = totalMilliseconds / 1000
        let (h, m, s) = (totalSeconds / 3600, (totalSeconds % 3600) / 60, totalSeconds % 60)
        return String(format: "%02d:%02d:%02d\(decimalSeparator)%03d", h, m, s, ms)
    }

    /// Subtitle timecodes have no way to express "before the start" or "not a
    /// number", so both collapse to zero here instead of formatting as `-1` or
    /// crashing `Int(_:)` on an infinity.
    private static func clamped(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return seconds
    }

    private static func cueBounds(for segment: TranscriptSegment) -> (TimeInterval, TimeInterval) {
        let start = clamped(segment.startMediaTime)
        let end = clamped(segment.endMediaTime)
        return (start, max(end, start + minimumCueDuration))
    }
}

// MARK: -

/// Unicode bidirectional isolates: U+2066 LRI, U+2067 RLI, U+2069 PDI.
///
/// Two separate failures have to be prevented, and they need different
/// isolates. Both were measured with CoreText — the renderer TextEdit, Safari
/// and every AppKit control use — by `Scripts/inspect-bidi.swift`, which lays
/// each exported line out twice, once with the base direction forced
/// left-to-right and once right-to-left, and compares the visual order of the
/// characters that come back.
///
/// **Inside a line.** The bidirectional algorithm resolves neutral characters
/// — the asterisks, the brackets, a trailing full stop — against the direction
/// it decided the whole line runs in. Measured: `**[00:12]**` beside Nastaliq
/// renders as `**]00:12[**` when the line resolves right-to-left. An isolate
/// around each run stops that.
///
/// **The order of the runs.** This is the one that is easy to miss, and the
/// earlier version of this file did miss it. A line's base direction also
/// decides the order of the top-level runs *in* it, so isolating each run
/// individually is not enough: with the runs isolated but the line unpinned,
/// the timestamp and the speech simply swap ends. And it is not only a line
/// that begins with Latin that is at risk — measured, `یہ deadline بہت اہم ہے`
/// has the Urdu either side of `deadline` as two separate top-level runs, and
/// which of them lands on the left depends on the reader. Pinning the line
/// itself is what fixes this.
///
/// Which way a line would otherwise resolve depends on the reader: an editor
/// set to an RTL locale picks a different base direction from one that is not,
/// and this user reads Urdu. So "it looks right here" is not evidence.
///
/// These characters are invisible in every editor and look like line noise in
/// a hex dump; they are load-bearing, and deleting them breaks the Urdu lines
/// without breaking any test that only compares text.
private enum Bidi {
    static let leftToRightIsolate = "\u{2066}"
    static let rightToLeftIsolate = "\u{2067}"
    static let popDirectionalIsolate = "\u{2069}"

    static func leftToRightRun(_ text: String) -> String {
        leftToRightIsolate + text + popDirectionalIsolate
    }

    static func rightToLeftRun(_ text: String) -> String {
        rightToLeftIsolate + text + popDirectionalIsolate
    }

    /// Isolates only when the text has a direction of its own to defend.
    /// Latin-only text in an LTR document needs nothing, and adding it anyway
    /// would put invisible characters in every line of an English transcript.
    static func run(_ text: String) -> String {
        TextScript.classify(text).isRightToLeft ? rightToLeftRun(text) : text
    }

    /// Pins a whole Markdown line to a left-to-right base direction, so the
    /// runs inside it keep the order they were written in.
    ///
    /// Markdown lines are structurally left-to-right — the `#`, the `-`, the
    /// timestamp column — with right-to-left speech embedded in them, so
    /// left-to-right is the correct base even for a line that is mostly Urdu.
    static func leftToRightLine(_ line: String) -> String {
        TextScript.classify(line).isRightToLeft ? leftToRightRun(line) : line
    }

    /// Pins a standalone paragraph of speech to a right-to-left base
    /// direction, but only when it mixes scripts.
    ///
    /// Plain text is the format people paste elsewhere, so it stays free of
    /// control characters wherever they would buy nothing: a paragraph of pure
    /// Nastaliq already resolves right-to-left from its own first strong
    /// character. One with an English word in it does not, and is the case
    /// where a reader would otherwise see the halves of a sentence swapped.
    static func rightToLeftParagraph(_ text: String) -> String {
        TranscriptExporter.isMixedDirection(text) ? rightToLeftRun(text) : text
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    var collapsedWhitespace: String {
        split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Cue payloads in both subtitle formats are line-delimited, so an embedded
    /// newline would end the cue early and turn the rest of the sentence into a
    /// parse error.
    var singleLine: String { collapsedWhitespace }
}
