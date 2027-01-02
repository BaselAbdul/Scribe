import Foundation
import Testing
@testable import ScribeCore

@Suite("TranscriptExport")
struct TranscriptExportTests {

    // Real observed output from the whisper engine rather than invented text,
    // so the round-trip assertions exercise the joining forms and the diacritic
    // sequences that actually turn up rather than a tidy subset of them.
    static let nastaliq = "معاف کیجئے مجھے آپ سے ایک ضروری بات کرنی ہے"
    static let devanagari = "यह पुस्तक बहुत रोचक है"
    static let english = "Sorry, I need to talk to you about something important."

    static let createdAt = Date(timeIntervalSince1970: 1_700_000_000)

    let exporter = TranscriptExporter()

    // MARK: Fixtures

    func makeSession(title: String = "Weekly Sync",
                     duration: TimeInterval = 125,
                     transcript: [TranscriptSegment] = []) -> Session {
        Session(id: UUID(uuidString: "6B29FC40-CA47-1067-B31D-00DD010662DA")!,
                title: title,
                createdAt: Self.createdAt,
                duration: duration,
                tracks: [Session.Track(source: .mixed,
                                       fileName: "mix.m4a",
                                       duration: duration,
                                       sampleRate: 48_000,
                                       channelCount: 2,
                                       byteCount: 1_024_000,
                                       segmentCount: 3)],
                transcript: transcript)
    }

    /// Urdu, English and Hindi in that order, with the Urdu segment flagged
    /// ambiguous — the case the whole export exists to get right.
    func makeSegments() -> [TranscriptSegment] {
        [
            TranscriptSegment(text: Self.nastaliq,
                              startMediaTime: 12.5,
                              endMediaTime: 17.25,
                              localeIdentifier: "ur_PK",
                              confidence: 0.91,
                              languageConfidence: 0.52,
                              isLanguageAmbiguous: true,
                              source: .microphone,
                              engineIdentifier: "whisper.large-v3-turbo-q5_0",
                              romanizedText: "maaf kijiye mujhe aap se ek zaroori baat karni hai"),
            TranscriptSegment(text: Self.english,
                              startMediaTime: 18.0,
                              endMediaTime: 22.75,
                              localeIdentifier: "en_US",
                              confidence: 0.97,
                              languageConfidence: 0.99,
                              source: .systemAudio,
                              engineIdentifier: "apple.en_US"),
            TranscriptSegment(text: Self.devanagari,
                              startMediaTime: 23.0,
                              endMediaTime: 26.5,
                              localeIdentifier: "hi_IN",
                              confidence: 0.88,
                              languageConfidence: 0.71,
                              source: .microphone,
                              engineIdentifier: "whisper.large-v3-turbo-q5_0"),
        ]
    }

    func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scribe.export.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url)
    }

    // MARK: Encoding

    /// The headline claim: Nastaliq goes to disk as UTF-8 and comes back
    /// identical, in every format, with no BOM in front of it. A BOM would also
    /// break the first SRT cue index, which has to be a bare integer.
    @Test func nastaliqSurvivesAByteLevelRoundTripInEveryFormat() throws {
        let segments = makeSegments()
        let session = makeSession(transcript: segments)

        try withTemporaryDirectory { directory in
            for format in TranscriptExportFormat.allCases {
                let url = try exporter.write(segments, session: session,
                                             format: format, to: directory)
                let data = try Data(contentsOf: url)

                #expect(data.prefix(3) != Data([0xEF, 0xBB, 0xBF]),
                        "\(format) wrote a byte-order mark")
                #expect(data.range(of: Data(Self.nastaliq.utf8)) != nil,
                        "\(format) did not contain the Urdu as UTF-8 bytes")

                let text = try #require(String(data: data, encoding: .utf8),
                                        "\(format) was not valid UTF-8")
                #expect(text.contains(Self.nastaliq))
                #expect(text.contains(Self.devanagari))
                #expect(url.pathExtension == format.fileExtension)
            }
        }
    }

    /// `JSONEncoder` is free to escape non-ASCII as `\uXXXX` and stay valid
    /// JSON. It does not, and this pins that: an export the user can read in
    /// any text editor is worth more than one that only survives a decoder.
    @Test func jsonWritesUrduAsLiteralUtf8RatherThanEscapes() throws {
        let segments = makeSegments()
        let data = try exporter.render(segments, session: makeSession(), format: .json)
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(data.range(of: Data(Self.nastaliq.utf8)) != nil)
        #expect(!text.contains("\\u06"))   // Arabic block escapes
        #expect(!text.contains("\\u09"))   // Devanagari block escapes
        // `.withoutEscapingSlashes`; without it every `/` in an engine
        // identifier or locale would arrive as `\/`.
        #expect(!text.contains("\\/"))
    }

    @Test func jsonRoundTripsEverySegmentField() throws {
        let segments = makeSegments()
        let session = makeSession(transcript: segments)
        let data = try exporter.render(segments, session: session, format: .json)

        let document = try TranscriptExporter.jsonDecoder()
            .decode(TranscriptExportDocument.self, from: data)

        #expect(document.segments == segments)
        #expect(document.export.formatVersion == TranscriptExporter.jsonFormatVersion)
        #expect(document.export.generator == "Scribe")
        #expect(document.export.scriptPreference == .urduNastaliq)
        #expect(document.session.id == session.id)
        #expect(document.session.title == session.title)
        #expect(document.session.createdAt == session.createdAt)
        #expect(document.session.duration == session.duration)
        #expect(document.session.tracks == session.tracks)

        let urdu = try #require(document.segments.first)
        #expect(urdu.text == Self.nastaliq)
        #expect(urdu.localeIdentifier == "ur_PK")
        #expect(urdu.language == .urdu)
        #expect(urdu.confidence == 0.91)
        #expect(urdu.languageConfidence == 0.52)
        #expect(urdu.isLanguageAmbiguous)
        #expect(!urdu.isLanguageOverridden)
        #expect(urdu.engineIdentifier == "whisper.large-v3-turbo-q5_0")
        #expect(urdu.romanizedText?.hasPrefix("maaf") == true)
        #expect(urdu.source == .microphone)
    }

    // MARK: Timecodes

    @Test func subRipTimecodesAreExact() {
        #expect(TranscriptExporter.subRipTime(0) == "00:00:00,000")
        #expect(TranscriptExporter.subRipTime(0.25) == "00:00:00,250")
        #expect(TranscriptExporter.subRipTime(0.999) == "00:00:00,999")
        #expect(TranscriptExporter.subRipTime(59.999) == "00:00:59,999")
        #expect(TranscriptExporter.subRipTime(60) == "00:01:00,000")
        #expect(TranscriptExporter.subRipTime(3600) == "01:00:00,000")
        #expect(TranscriptExporter.subRipTime(3661.5) == "01:01:01,500")
        #expect(TranscriptExporter.subRipTime(37_230.077) == "10:20:30,077")
        // A negative offset cannot be expressed, so it clamps rather than
        // emitting `-1:59:59,000`, which no parser accepts.
        #expect(TranscriptExporter.subRipTime(-4) == "00:00:00,000")
        #expect(TranscriptExporter.subRipTime(.infinity) == "00:00:00,000")
        #expect(TranscriptExporter.subRipTime(.nan) == "00:00:00,000")
    }

    @Test func webVTTUsesADotForTheDecimalSeparator() {
        #expect(TranscriptExporter.webVTTTime(3661.5) == "01:01:01.500")
        #expect(TranscriptExporter.webVTTTime(0.25) == "00:00:00.250")
    }

    @Test func readableTimestampsWidenOnlyAtTheHour() {
        #expect(TranscriptExporter.mediaTimestamp(0) == "00:00")
        #expect(TranscriptExporter.mediaTimestamp(9) == "00:09")
        #expect(TranscriptExporter.mediaTimestamp(72.9) == "01:12")
        #expect(TranscriptExporter.mediaTimestamp(3599) == "59:59")
        #expect(TranscriptExporter.mediaTimestamp(3600) == "1:00:00")
        #expect(TranscriptExporter.mediaTimestamp(3725) == "1:02:05")
    }

    // MARK: SubRip

    @Test func subRipCuesAreSequentialAndWellFormed() throws {
        let segments = makeSegments()
        let data = try exporter.render(segments, session: makeSession(), format: .srt)
        let text = try #require(String(data: data, encoding: .utf8))

        let blocks = text.components(separatedBy: "\n\n").filter { !$0.isEmpty }
        #expect(blocks.count == 3)

        for (offset, block) in blocks.enumerated() {
            let lines = block.components(separatedBy: "\n")
            #expect(lines.count == 3)
            #expect(lines[0] == "\(offset + 1)")
            #expect(lines[1].contains(" --> "))
        }
        #expect(text.hasPrefix("1\n00:00:12,500 --> 00:00:17,250\n\(Self.nastaliq)"))
        // Directional control characters belong in Markdown, not in a cue
        // payload the player re-lays-out itself.
        #expect(text.rangeOfCharacter(from: Self.isolateCharacters) == nil)
    }

    /// Whisper returns single-token utterances with identical start and end
    /// times. A cue of zero length is dropped by some players and divides by
    /// zero in others, so it has to be widened.
    @Test func degenerateDurationsBecomeAMinimumLengthCue() throws {
        let segments = [
            TranscriptSegment(text: "Haan.", startMediaTime: 5, endMediaTime: 5,
                              localeIdentifier: "ur_PK"),
            TranscriptSegment(text: "Ji.", startMediaTime: 10, endMediaTime: 9,
                              localeIdentifier: "ur_PK"),
        ]
        let text = try #require(String(
            data: try exporter.render(segments, session: makeSession(), format: .srt),
            encoding: .utf8))

        #expect(!text.contains("00:00:05,000 --> 00:00:05,000"))
        #expect(text.contains("00:00:05,000 --> 00:00:05,500"))
        #expect(text.contains("00:00:10,000 --> 00:00:10,500"))

        let vtt = try #require(String(
            data: try exporter.render(segments, session: makeSession(), format: .webVTT),
            encoding: .utf8))
        #expect(vtt.contains("00:00:05.000 --> 00:00:05.500"))
    }

    // MARK: WebVTT

    @Test func webVTTTagsCuesWithTheirLanguageAndKeepsPureScriptPayloadsClean() throws {
        let segments = makeSegments()
        let data = try exporter.render(segments, session: makeSession(), format: .webVTT)
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(text.hasPrefix("WEBVTT"))
        // Every fixture here is a single script, so every cue already resolves
        // correctly from its own first strong character and none of them needs
        // a control character spent on it.
        #expect(text.rangeOfCharacter(from: Self.isolateCharacters) == nil)

        let lines = text.components(separatedBy: "\n")
        #expect(lines.filter { $0.contains(" --> ") }.count == 3)
        #expect(lines.contains("1-ur"))
        #expect(lines.contains("2-en"))
        #expect(lines.contains("3-hi"))
    }

    /// Direction follows the script that is actually written, not the language
    /// tag: an Urdu segment still holding Apple's romanized text is Latin on
    /// screen and would be laid out backwards if it were marked RTL.
    @Test func romanizedUrduIsNotMarkedRightToLeft() throws {
        let segments = [TranscriptSegment(text: "maaf kijiye",
                                          startMediaTime: 0,
                                          endMediaTime: 2,
                                          localeIdentifier: "ur_PK")]
        let text = try #require(String(
            data: try exporter.render(segments, session: makeSession(), format: .webVTT),
            encoding: .utf8))
        #expect(text.rangeOfCharacter(from: Self.isolateCharacters) == nil)
        #expect(text.contains("\nmaaf kijiye\n"))
    }

    /// WebVTT defines six cue settings and no `direction`. An earlier version
    /// of the exporter wrote `direction:rtl`, which every conforming parser is
    /// required to ignore — it read as right-to-left support and was inert.
    /// Direction now lives in the cue text, which is where the spec derives it
    /// from.
    @Test func webVTTDoesNotEmitTheInertDirectionCueSetting() throws {
        let data = try exporter.render(makeSegments(), session: makeSession(), format: .webVTT)
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(!text.contains("direction:"))
        // A timing line is exactly `start --> end` and carries no settings.
        for timing in text.components(separatedBy: "\n").filter({ $0.contains(" --> ") }) {
            #expect(timing.components(separatedBy: " ").count == 3, "\(timing)")
        }
    }

    // MARK: Markdown

    @Test func markdownIsolatesRightToLeftRunsButLeavesLatinLinesAlone() throws {
        let segments = makeSegments()
        let data = try exporter.render(segments, session: makeSession(), format: .markdown)
        let text = try #require(String(data: data, encoding: .utf8))
        let lines = text.components(separatedBy: "\n")

        // The fixture has microphone and system-audio segments, so the badges
        // name the speaker rather than the capture path. See
        // `SpeakerAttribution`: on a recording that can support the split, who
        // said it is the useful half of the same fact.
        let urduLine = try #require(lines.first { $0.contains(Self.nastaliq) })
        #expect(urduLine.contains("\u{2067}\(Self.nastaliq)\u{2069}"))
        #expect(urduLine.contains("\u{2066}**[00:12]** *(UR · You)*\u{2069}"))
        // And the whole line is pinned, or the two isolated runs above would
        // still swap ends for a reader whose editor resolves the line RTL.
        // The footnote marker is Latin and belongs outside the Urdu run but
        // inside the line, which is exactly where it lands.
        #expect(urduLine == "\u{2066}"
                + "\u{2066}**[00:12]** *(UR · You)*\u{2069}"
                + " \u{2067}\(Self.nastaliq)\u{2069}"
                + "[^hindustani]"
                + "\u{2069}")

        let englishLine = try #require(lines.first { $0.contains(Self.english) })
        #expect(englishLine == "**[00:18]** *(EN · Other participants)* \(Self.english)")

        // Devanagari reads left to right; isolating it would be invisible noise
        // in the file for no gain.
        let hindiLine = try #require(lines.first { $0.contains(Self.devanagari) })
        #expect(hindiLine == "**[00:23]** *(HI · You)* \(Self.devanagari)")
    }

    @Test func markdownCarriesTitleMetadataAndOneAmbiguityFootnote() throws {
        let segments = makeSegments()
        let session = makeSession(transcript: segments)
        let data = try exporter.render(segments, session: session, format: .markdown)
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(text.hasPrefix("# Weekly Sync\n"))
        // The recorded-at line is in the machine's own zone, so the expected
        // string is derived rather than hard-coded; what is pinned is that it
        // is unlocalised and fixed-width.
        #expect(text.contains("- Recorded: \(Self.expectedRecordedAt)"))
        #expect(text.contains("- Duration: 2:05"))
        #expect(text.contains("- Segments: 3 (English 1, Urdu 1, Hindi 1)"))

        // One marker on the ambiguous segment, one definition at the bottom.
        #expect(text.components(separatedBy: "[^hindustani]").count == 3)
        #expect(text.contains("[^hindustani]: Urdu and Hindi are the same spoken language"))
    }

    @Test func markdownIsolatesARightToLeftTitleSoTheHeadingMarkerStaysPut() throws {
        let session = makeSession(title: Self.nastaliq)
        let text = try #require(String(
            data: try exporter.render([], session: session, format: .markdown),
            encoding: .utf8))
        // The `#` is a neutral character next to an RTL run, so without the
        // outer isolate it renders at the far end of the heading and the line
        // stops being a heading at all.
        #expect(text.hasPrefix("\u{2066}# \u{2067}\(Self.nastaliq)\u{2069}\u{2069}\n"))
    }

    @Test func markdownLeavesALatinTitleUntouched() throws {
        let text = try #require(String(
            data: try exporter.render([], session: makeSession(title: "Weekly Sync"),
                                      format: .markdown),
            encoding: .utf8))
        #expect(text.hasPrefix("# Weekly Sync\n"))
        #expect(text.rangeOfCharacter(from: Self.isolateCharacters) == nil)
    }

    @Test func markdownOmitsTheFootnoteWhenNothingIsAmbiguous() throws {
        let segments = [TranscriptSegment(text: Self.english,
                                          startMediaTime: 0,
                                          endMediaTime: 3,
                                          localeIdentifier: "en_US")]
        let text = try #require(String(
            data: try exporter.render(segments, session: makeSession(), format: .markdown),
            encoding: .utf8))
        #expect(!text.contains("[^hindustani]"))
    }

    // MARK: Plain text

    @Test func plainTextIsWordsOnlyWithNoControlCharacters() throws {
        let segments = makeSegments()
        let data = try exporter.render(segments, session: makeSession(), format: .plainText)
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(text == "\(Self.nastaliq)\n\n\(Self.english)\n\n\(Self.devanagari)\n")
        #expect(!text.contains("["))
        #expect(!text.contains("00:12"))
        // Isolates here would corrupt anything the text is pasted into and
        // would break a plain string comparison downstream.
        #expect(text.rangeOfCharacter(from: Self.isolateCharacters) == nil)
    }

    @Test func plainTextJoinsRunsOfTheSameLanguageAndSource() throws {
        let segments = [
            TranscriptSegment(text: "First.", startMediaTime: 0, endMediaTime: 1,
                              localeIdentifier: "en_US", source: .microphone),
            TranscriptSegment(text: "Second.", startMediaTime: 1, endMediaTime: 2,
                              localeIdentifier: "en_US", source: .microphone),
            // Same language, different capture path: a different speaker, so a
            // new paragraph.
            TranscriptSegment(text: "Third.", startMediaTime: 2, endMediaTime: 3,
                              localeIdentifier: "en_US", source: .systemAudio),
            TranscriptSegment(text: Self.nastaliq, startMediaTime: 3, endMediaTime: 4,
                              localeIdentifier: "ur_PK", source: .systemAudio),
        ]
        let text = try #require(String(
            data: try exporter.render(segments, session: makeSession(), format: .plainText),
            encoding: .utf8))
        #expect(text == "First. Second.\n\nThird.\n\n\(Self.nastaliq)\n")
    }

    // MARK: Ordering and degenerate input

    @Test func segmentsAreOrderedByStartTimeRegardlessOfInputOrder() throws {
        let shuffled = [
            TranscriptSegment(text: "third", startMediaTime: 30, endMediaTime: 31),
            TranscriptSegment(text: "first", startMediaTime: 10, endMediaTime: 11),
            TranscriptSegment(text: "second", startMediaTime: 20, endMediaTime: 21),
        ]
        let session = makeSession()

        let srt = try #require(String(
            data: try exporter.render(shuffled, session: session, format: .srt),
            encoding: .utf8))
        #expect(srt.hasPrefix("1\n00:00:10,000 --> 00:00:11,000\nfirst\n\n"
                              + "2\n00:00:20,000 --> 00:00:21,000\nsecond\n\n"
                              + "3\n00:00:30,000 --> 00:00:31,000\nthird\n\n"))

        let plain = try #require(String(
            data: try exporter.render(shuffled, session: session, format: .plainText),
            encoding: .utf8))
        #expect(plain == "first second third\n")

        let json = try TranscriptExporter.jsonDecoder().decode(
            TranscriptExportDocument.self,
            from: try exporter.render(shuffled, session: session, format: .json))
        #expect(json.segments.map(\.text) == ["first", "second", "third"])
    }

    @Test func emptyTranscriptProducesValidOutputInEveryFormat() throws {
        let session = makeSession(transcript: [])

        try withTemporaryDirectory { directory in
            for format in TranscriptExportFormat.allCases {
                let url = try exporter.write([], session: session, format: format, to: directory)
                let data = try Data(contentsOf: url)
                let text = try #require(String(data: data, encoding: .utf8))

                switch format {
                case .plainText, .srt:
                    #expect(text.isEmpty)
                case .markdown:
                    #expect(text.hasPrefix("# Weekly Sync\n"))
                    #expect(text.contains("- Segments: 0"))
                case .json:
                    let document = try TranscriptExporter.jsonDecoder()
                        .decode(TranscriptExportDocument.self, from: data)
                    #expect(document.segments.isEmpty)
                case .webVTT:
                    #expect(text.hasPrefix("WEBVTT"))
                    #expect(!text.contains(" --> "))
                }
            }
        }
    }

    /// A recogniser that heard only silence emits empty segments. They carry no
    /// words, so they are dropped from the readable formats — but the JSON is
    /// the archival copy and keeps them.
    @Test func blankSegmentsAreDroppedFromCueFormatsButKeptInJSON() throws {
        let segments = [
            TranscriptSegment(text: "   ", startMediaTime: 0, endMediaTime: 1),
            TranscriptSegment(text: "Real words.", startMediaTime: 1, endMediaTime: 2),
        ]
        let session = makeSession()

        let srt = try #require(String(
            data: try exporter.render(segments, session: session, format: .srt),
            encoding: .utf8))
        #expect(srt == "1\n00:00:01,000 --> 00:00:02,000\nReal words.\n\n")

        let json = try TranscriptExporter.jsonDecoder().decode(
            TranscriptExportDocument.self,
            from: try exporter.render(segments, session: session, format: .json))
        #expect(json.segments.count == 2)
    }

    /// A newline inside a cue payload ends the cue early and turns the rest of
    /// the sentence into a parse error.
    @Test func multiLineSegmentTextIsFlattenedInCueFormats() throws {
        let segments = [TranscriptSegment(text: "One\nTwo\n\nThree",
                                          startMediaTime: 0, endMediaTime: 2)]
        let srt = try #require(String(
            data: try exporter.render(segments, session: makeSession(), format: .srt),
            encoding: .utf8))
        #expect(srt == "1\n00:00:00,000 --> 00:00:02,000\nOne Two Three\n\n")
    }

    // MARK: File naming

    @Test func suggestedFileNameStripsPathSeparatorsAndLeadingDots() {
        let session = makeSession(title: "../../etc/passwd: my meeting")
        let name = exporter.suggestedFileName(for: session, format: .markdown)

        #expect(name == "etc passwd my meeting.md")
        #expect(!name.contains("/"))
        #expect(!name.contains(":"))
        #expect(!name.hasPrefix("."))
    }

    @Test func suggestedFileNameKeepsANastaliqTitleIntact() {
        let session = makeSession(title: Self.nastaliq)
        let name = exporter.suggestedFileName(for: session, format: .plainText)

        #expect(name == "\(Self.nastaliq).txt")
        #expect(!name.contains("/"))
        #expect(!name.contains(":"))
        #expect(!name.hasPrefix("."))
    }

    @Test func suggestedFileNameFallsBackWhenNothingUsableSurvives() {
        for hostile in ["...", "/", "   ", "", "\\/:", "..", ". . ."] {
            let name = exporter.suggestedFileName(for: makeSession(title: hostile), format: .json)
            #expect(name == "Transcript.json", "title \(hostile.debugDescription)")
        }
    }

    @Test func suggestedFileNameCollapsesWhitespaceAndFitsTheFilesystemLimit() {
        let noisy = makeSession(title: "  Standup\twith\nthe   team  ")
        #expect(exporter.suggestedFileName(for: noisy, format: .srt)
                == "Standup with the team.srt")

        // Nastaliq costs two bytes a letter, so a title well inside 255
        // characters can still overrun a 255-byte path component.
        let long = makeSession(title: String(repeating: Self.nastaliq + " ", count: 20))
        let name = exporter.suggestedFileName(for: long, format: .webVTT)
        #expect(name.utf8.count <= 255)
        #expect(name.hasSuffix(".vtt"))
        #expect(String(data: Data(name.utf8), encoding: .utf8) == name)
    }

    // MARK: Format descriptors

    @Test func formatsDescribeThemselvesConsistently() {
        #expect(TranscriptExportFormat.allCases.count == 5)
        #expect(TranscriptExportFormat.allCases.map(\.fileExtension)
                == ["txt", "md", "json", "srt", "vtt"])
        #expect(TranscriptExportFormat.json.utTypeIdentifier == "public.json")
        #expect(TranscriptExportFormat.markdown.utTypeIdentifier == "net.daringfireball.markdown")
        #expect(TranscriptExportFormat.srt.utTypeIdentifier == "public.plain-text")
        for format in TranscriptExportFormat.allCases {
            #expect(!format.displayName.isEmpty)
        }
    }

    @Test func writingIntoAPathOccupiedByAFileFails() throws {
        try withTemporaryDirectory { directory in
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            let occupied = directory.appendingPathComponent("not-a-folder")
            try Data("x".utf8).write(to: occupied)

            #expect(throws: TranscriptExportError.destinationIsNotADirectory(occupied)) {
                try exporter.write([], session: makeSession(), format: .json, to: occupied)
            }
        }
    }

    /// The preference is the tie-break for text the router never resolved to a
    /// register, which is the one place the exporter is not purely a formatter.
    @Test func scriptPreferenceLabelsUnresolvedHindustani() throws {
        let segments = [TranscriptSegment(text: "haan theek hai",
                                          startMediaTime: 0,
                                          endMediaTime: 2,
                                          localeIdentifier: "mul")]
        let session = makeSession()

        let urduFirst = try #require(String(
            data: try TranscriptExporter(scriptPreference: .urduNastaliq)
                .render(segments, session: session, format: .markdown),
            encoding: .utf8))
        #expect(urduFirst.contains("*(UR · Both sides)*"))

        let hindiFirst = try #require(String(
            data: try TranscriptExporter(scriptPreference: .devanagari)
                .render(segments, session: session, format: .markdown),
            encoding: .utf8))
        #expect(hindiFirst.contains("*(HI · Both sides)*"))

        // Once whisper has written it in a script, the script decides and the
        // preference no longer applies.
        let written = [TranscriptSegment(text: Self.nastaliq,
                                         startMediaTime: 0,
                                         endMediaTime: 2,
                                         localeIdentifier: "mul")]
        let resolved = try #require(String(
            data: try TranscriptExporter(scriptPreference: .devanagari)
                .render(written, session: session, format: .markdown),
            encoding: .utf8))
        #expect(resolved.contains("*(UR · Both sides)*"))
    }

    // MARK: Mixed-direction text

    /// An English word inside an Urdu sentence — the case that renders in two
    /// different orders depending on who opens the file, and the one the
    /// earlier fixtures in this suite all avoided by using a single script per
    /// segment. `Scripts/inspect-bidi.swift` measures the rendering itself
    /// with CoreText; these tests pin the bytes that make it come out right.
    static let mixedDirection = "یہ deadline بہت اہم ہے، Q3 تک"

    @Test func mixedDirectionTextIsRecognisedAndPureScriptTextIsNot() {
        #expect(TranscriptExporter.isMixedDirection(Self.mixedDirection))
        #expect(!TranscriptExporter.isMixedDirection(Self.nastaliq))
        #expect(!TranscriptExporter.isMixedDirection(Self.english))
        #expect(!TranscriptExporter.isMixedDirection(Self.devanagari))
        // Devanagari is left-to-right, so Latin inside it is no conflict.
        #expect(!TranscriptExporter.isMixedDirection("यह deadline बहुत अच्छा है"))
        // Digits and punctuation are not Latin letters and settle from the
        // surrounding strong characters.
        #expect(!TranscriptExporter.isMixedDirection("مجھے 42 چاہیے۔"))
    }

    func mixedSegments() -> [TranscriptSegment] {
        [
            TranscriptSegment(text: Self.mixedDirection,
                              startMediaTime: 5, endMediaTime: 9,
                              localeIdentifier: "ur_PK", source: .microphone),
            TranscriptSegment(text: Self.nastaliq,
                              startMediaTime: 9, endMediaTime: 13,
                              localeIdentifier: "ur_PK", source: .microphone),
        ]
    }

    @Test func subRipIsolatesOnlyTheMixedDirectionCue() throws {
        let text = try #require(String(
            data: try exporter.render(mixedSegments(), session: makeSession(), format: .srt),
            encoding: .utf8))

        #expect(text.contains("\u{2067}\(Self.mixedDirection)\u{2069}\n"))
        // The pure-Nastaliq cue is already unambiguous, so it stays clean.
        #expect(text.contains("\n\(Self.nastaliq)\n"))
        #expect(!text.contains("\u{2067}\(Self.nastaliq)"))
    }

    @Test func webVTTIsolatesOnlyTheMixedDirectionCue() throws {
        let text = try #require(String(
            data: try exporter.render(mixedSegments(), session: makeSession(), format: .webVTT),
            encoding: .utf8))

        #expect(text.contains("\u{2067}\(Self.mixedDirection)\u{2069}\n"))
        #expect(text.contains("\n\(Self.nastaliq)\n"))
    }

    @Test func plainTextIsolatesOnlyAMixedDirectionParagraph() throws {
        let mixedOnly = try #require(String(
            data: try exporter.render([mixedSegments()[0]], session: makeSession(),
                                      format: .plainText),
            encoding: .utf8))
        #expect(mixedOnly == "\u{2067}\(Self.mixedDirection)\u{2069}\n")

        let pureOnly = try #require(String(
            data: try exporter.render([mixedSegments()[1]], session: makeSession(),
                                      format: .plainText),
            encoding: .utf8))
        #expect(pureOnly == "\(Self.nastaliq)\n")
    }

    @Test func markdownKeepsMixedDirectionSpeechInOneIsolatedRun() throws {
        let text = try #require(String(
            data: try exporter.render(mixedSegments(), session: makeSession(),
                                      format: .markdown),
            encoding: .utf8))
        let line = try #require(text.components(separatedBy: "\n")
            .first { $0.contains(Self.mixedDirection) })

        // One isolate around the whole utterance, so the Urdu either side of
        // `deadline` cannot become two runs that get reordered around it.
        #expect(line.contains("\u{2067}\(Self.mixedDirection)\u{2069}"))
        #expect(line.hasPrefix("\u{2066}\u{2066}**[00:05]**"))
    }

    /// The words have to survive the controls: stripping the isolates from any
    /// format must give back exactly what the recogniser produced, or the
    /// export has quietly become lossy.
    @Test func strippingIsolatesRecoversTheOriginalTextInEveryFormat() throws {
        let segments = mixedSegments() + makeSegments()
        let session = makeSession(transcript: segments)

        for format in TranscriptExportFormat.allCases {
            let data = try exporter.render(segments, session: session, format: format)
            let text = try #require(String(data: data, encoding: .utf8), "\(format)")
            let stripped = String(text.unicodeScalars.filter {
                !Self.isolateScalars.contains($0)
            })
            for expected in [Self.mixedDirection, Self.nastaliq, Self.devanagari, Self.english] {
                #expect(stripped.contains(expected),
                        "\(format) lost \(expected.prefix(12))… once isolates were removed")
            }
        }
    }

    /// JSON is the archival copy and is consumed by machines, so it must carry
    /// no presentation-layer control characters at all.
    @Test func jsonNeverCarriesDirectionalControls() throws {
        let segments = mixedSegments() + makeSegments()
        let data = try exporter.render(segments, session: makeSession(), format: .json)
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(text.rangeOfCharacter(from: Self.isolateCharacters) == nil)
        let document = try TranscriptExporter.jsonDecoder()
            .decode(TranscriptExportDocument.self, from: data)
        #expect(document.segments.map(\.text).contains(Self.mixedDirection))
        #expect(document.segments == segments.sorted { $0.startMediaTime < $1.startMediaTime })
    }

    static let isolateCharacters = CharacterSet(charactersIn: "\u{2066}\u{2067}\u{2068}\u{2069}")
    static let isolateScalars: Set<Unicode.Scalar> = ["\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}"]

    static let expectedRecordedAt: String = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: createdAt)
    }()
}
