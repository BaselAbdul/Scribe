import Foundation
import Testing
@testable import ScribeCore

/// Tests for the decisions screen text capture makes, none of which need a
/// screen: when a frame counts as changed, when two captures are the same slide,
/// what may be claimed about which languages can be read, and what it all cost.
@Suite("Screen text")
struct ScreenTextTests {

    // MARK: Frame fingerprints

    @Test("An identical frame fingerprints identically")
    func identicalFramesMatch() {
        let grid = (0..<72).map { Double($0 % 9) * 20 }
        let first = FrameFingerprint(luminance: grid)
        let second = FrameFingerprint(luminance: grid)
        #expect(first == second)
        #expect(first.distance(to: second) == 0)
        #expect(!first.isMeaningfullyDifferent(from: second))
    }

    @Test("A fingerprint is 64 bits over a 9x8 grid")
    func gridProducesSixtyFourBits() {
        // One bit per horizontally adjacent pair: 8 rows of 8 comparisons.
        #expect((FrameFingerprint.gridWidth - 1) * FrameFingerprint.gridHeight == 64)
        // A strictly increasing row sets every bit in it.
        let ascending = (0..<72).map { Double($0 % 9) }
        #expect(FrameFingerprint(luminance: ascending).bits == UInt64.max)
        let descending = (0..<72).map { Double(8 - ($0 % 9)) }
        #expect(FrameFingerprint(luminance: descending).bits == 0)
    }

    @Test("Overall brightness alone does not read as a change")
    func brightnessShiftIsNotAChange() {
        // A room light coming on, or a window losing focus and dimming: every
        // pixel moves and the layout does not. A difference hash is chosen over
        // an average hash precisely so this is invisible.
        let grid = (0..<72).map { Double($0 % 9) * 10 + 40 }
        let brighter = grid.map { $0 + 60 }
        let dimmer = grid.map { $0 * 0.5 }
        let base = FrameFingerprint(luminance: grid)
        #expect(base.distance(to: FrameFingerprint(luminance: brighter)) == 0)
        #expect(base.distance(to: FrameFingerprint(luminance: dimmer)) == 0)
    }

    @Test("A layout change reads as a change")
    func layoutChangeIsDetected() {
        // Text at this resolution is alternating light and dark across a row —
        // words and the gaps between them — so a slide gaining lines of text
        // flips bits wherever a new light/dark boundary appears.
        var blank = (0..<72).map { _ in 240.0 }
        var withText = blank
        for row in [2, 4, 6] {
            for column in 0..<9 where column.isMultiple(of: 2) {
                withText[row * 9 + column] = 20
            }
        }
        // And a different slide: text on different rows.
        var otherText = blank
        for row in [1, 3, 5, 7] {
            for column in 0..<9 where !column.isMultiple(of: 2) {
                otherText[row * 9 + column] = 20
            }
        }
        blank[0] = 239  // avoid a perfectly flat grid, which has no gradients at all

        let empty = FrameFingerprint(luminance: blank)
        let first = FrameFingerprint(luminance: withText)
        let second = FrameFingerprint(luminance: otherText)

        #expect(empty.isMeaningfullyDifferent(from: first))
        #expect(first.isMeaningfullyDifferent(from: second))
        // Well clear of the threshold, not scraping past it.
        #expect(empty.distance(to: first) > 8)
    }

    @Test("The change threshold sits below the smallest real slide change measured")
    func thresholdIsBelowMeasuredMinimum() {
        // Spikes/S5-ScreenText measured 11, 13 and 6 between consecutive slides
        // of one deck, and 0 for an identical re-render. The threshold has to be
        // under the smallest real change and over zero.
        #expect(FrameFingerprint.changeThreshold > 0)
        #expect(FrameFingerprint.changeThreshold < 6)
    }

    // MARK: Deduplication

    private func entry(_ text: String,
                       at time: TimeInterval,
                       lastSeen: TimeInterval? = nil) -> ScreenTextEntry {
        ScreenTextEntry(text: text,
                        mediaTime: time,
                        lastSeenMediaTime: lastSeen ?? time,
                        appName: "Microsoft Teams",
                        windowTitle: "Q3 Review",
                        confidence: 0.5,
                        recognitionLevel: .fast)
    }

    @Test("The same slide seen again extends the span instead of being stored twice")
    func repeatedSlideFolds() {
        let deduplicator = ScreenTextDeduplicator()
        var entries: [ScreenTextEntry] = []

        let first = entry("Q3 Platform Review\nOwner: Basel\nDeadline: 14 November", at: 10)
        #expect(deduplicator.offer(first, to: &entries) == .added(index: 0))

        // Same slide, twenty seconds later, with the OCR wobble that a redraw
        // actually produces: a lost space and a changed case.
        let again = entry("Q3 Platform Review\nOwner:Basel\nDEADLINE: 14 November",
                          at: 30, lastSeen: 30)
        let outcome = deduplicator.offer(again, to: &entries)
        #expect(outcome == .folded(intoID: first.id))
        #expect(entries.count == 1)
        #expect(entries[0].repeatCount == 2)
        #expect(entries[0].lastSeenMediaTime == 30)
        // The first sighting's timestamp is what aligns with the speech, so it
        // must not be replaced by the later one.
        #expect(entries[0].mediaTime == 10)
        #expect(entries[0].duration == 20)
    }

    @Test("A genuinely different slide is stored separately")
    func differentSlideIsAdded() {
        let deduplicator = ScreenTextDeduplicator()
        var entries: [ScreenTextEntry] = []
        deduplicator.offer(entry("Q3 Platform Review\nOwner: Basel", at: 10), to: &entries)
        deduplicator.offer(entry("Revenue by region\nEMEA 412,000\nAPAC 268,500", at: 60),
                           to: &entries)
        #expect(entries.count == 2)
        #expect(entries[1].mediaTime == 60)
    }

    @Test("Going back a slide does not store it again")
    func revisitedSlideFolds() {
        // Presenters go back. Comparing only against the immediately previous
        // entry would store the earlier slide a second time.
        let deduplicator = ScreenTextDeduplicator()
        var entries: [ScreenTextEntry] = []
        let opening = entry("Q3 Platform Review\nOwner: Basel", at: 10)
        deduplicator.offer(opening, to: &entries)
        deduplicator.offer(entry("Revenue by region\nEMEA 412,000", at: 60), to: &entries)
        deduplicator.offer(entry("Action items\nShip the migration", at: 90), to: &entries)
        let backAgain = deduplicator.offer(entry("Q3 Platform Review\nOwner: Basel", at: 150),
                                          to: &entries)
        #expect(backAgain == .folded(intoID: opening.id))
        #expect(entries.count == 3)
    }

    @Test("A longer read of the same screen replaces a clipped one")
    func longerReadWins() {
        // A window still drawing gets its last line clipped, and the next capture
        // a second later has it. The fuller text is the better record, and it
        // belongs on the entry that already carries the earlier timestamp.
        let deduplicator = ScreenTextDeduplicator()
        var entries: [ScreenTextEntry] = []
        deduplicator.offer(entry("Action items\nShip the migration", at: 10), to: &entries)
        deduplicator.offer(entry("Action items\nShip the migration\nConfirm the vendor quote",
                                 at: 11), to: &entries)
        #expect(entries.count == 1)
        #expect(entries[0].text.contains("vendor quote"))
        #expect(entries[0].mediaTime == 10)
    }

    @Test("A slide revealing its bullets one at a time is one entry, not four")
    func progressiveRevealFolds() {
        // Builds are common in decks and each step adds words without
        // contradicting the previous one, which drops set overlap well below the
        // similarity threshold. Containment is what keeps this from becoming four
        // near-identical entries.
        let deduplicator = ScreenTextDeduplicator()
        var entries: [ScreenTextEntry] = []
        deduplicator.offer(entry("Action items", at: 10), to: &entries)
        deduplicator.offer(entry("Action items\nShip the index migration", at: 14), to: &entries)
        deduplicator.offer(entry("Action items\nShip the index migration\nConfirm the vendor quote",
                                 at: 18), to: &entries)
        deduplicator.offer(entry("""
            Action items
            Ship the index migration
            Confirm the vendor quote
            Re-run the load test
            """, at: 22), to: &entries)
        #expect(entries.count == 1)
        #expect(entries[0].mediaTime == 10)
        #expect(entries[0].lastSeenMediaTime == 22)
        #expect(entries[0].repeatCount == 4)
        #expect(entries[0].text.contains("load test"))
    }

    @Test("A scrolled document is a new screen rather than an extension")
    func scrollingIsNotAnExtension() {
        // Scrolling removes words as well as adding them, so it is not a
        // containment of what came before and must not fold.
        let deduplicator = ScreenTextDeduplicator()
        var entries: [ScreenTextEntry] = []
        deduplicator.offer(entry("""
            paragraph one about the migration
            paragraph two about the schema
            paragraph three about the rollout
            """, at: 10), to: &entries)
        deduplicator.offer(entry("""
            paragraph five about the vendor
            paragraph six about the budget
            paragraph seven about the timeline
            """, at: 20), to: &entries)
        #expect(entries.count == 2)
    }

    @Test("A two-word window does not fold into every slide that shares a word")
    func shortTextDoesNotOverFold() {
        let deduplicator = ScreenTextDeduplicator()
        var entries: [ScreenTextEntry] = []
        deduplicator.offer(entry("Loading", at: 5), to: &entries)
        deduplicator.offer(entry("Loading the quarterly revenue summary for EMEA and APAC",
                                 at: 9), to: &entries)
        #expect(entries.count == 2)
    }

    @Test("An empty capture is discarded rather than stored")
    func emptyCaptureIsDiscarded() {
        let deduplicator = ScreenTextDeduplicator()
        var entries: [ScreenTextEntry] = []
        let outcome = deduplicator.offer(entry("   \n  \n", at: 10), to: &entries)
        guard case .discarded = outcome else {
            Issue.record("expected an empty capture to be discarded, got \(outcome)")
            return
        }
        #expect(entries.isEmpty)
    }

    @Test("Numbers on a slide are not folded away")
    func digitsAreSignificant() {
        // Two revenue slides differing only in their figures are different
        // slides, and the figures are usually the whole point.
        let deduplicator = ScreenTextDeduplicator()
        var entries: [ScreenTextEntry] = []
        deduplicator.offer(entry("Revenue\nEMEA 412,000\nAPAC 268,500", at: 10), to: &entries)
        deduplicator.offer(entry("Revenue\nEMEA 902,300\nAPAC 771,100", at: 40), to: &entries)
        #expect(entries.count == 2)
    }

    // MARK: Confidence floor

    @Test("Devanagari garbage is dropped and clean text is kept")
    func confidenceFloorSeparatesMeasuredCases() {
        // The measured values from Spikes/S5-ScreenText: clean English comes back
        // at 0.500 from the fast level, and Devanagari it cannot read comes back
        // as Latin nonsense at 0.300.
        let lines = [ScreenTextLine(text: "Deadline: 14 November 2026", confidence: 0.5),
                     ScreenTextLine(text: "QIT TS[ 63tt", confidence: 0.3)]
        let entry = ScreenText.entry(from: lines,
                                    mediaTime: 42,
                                    appName: "Keynote",
                                    windowTitle: "Q3.key",
                                    level: .fast)
        #expect(entry != nil)
        #expect(entry?.text == "Deadline: 14 November 2026")
        #expect(entry?.droppedLineCount == 1)
        #expect(entry?.confidence == 0.5)
    }

    @Test("A screen with nothing readable on it produces no entry at all")
    func nothingReadableProducesNil() {
        // What a screenful of Nastaliq measures as: recognition returns nothing.
        #expect(ScreenText.entry(from: [],
                                mediaTime: 10,
                                appName: "Safari",
                                windowTitle: nil,
                                level: .fast) == nil)
        // And what it looks like when everything present is below the floor.
        let garbage = [ScreenTextLine(text: "TgT 63tt", confidence: 0.3)]
        #expect(ScreenText.entry(from: garbage,
                                mediaTime: 10,
                                appName: "Safari",
                                windowTitle: nil,
                                level: .fast) == nil)
    }

    // MARK: Two passes, one reading

    @Test("Language order is not cosmetic, and both orders are asked for")
    func bothLanguageOrdersExist() throws {
        let accurate = ScreenTextRecognitionLevel.accurate
        let second = try #require(accurate.secondPassLanguages)
        // The same languages, the other way round. Which one comes first decides
        // whether Devanagari is read or turned into Latin nonsense.
        #expect(Set(second) == Set(accurate.requestedLanguages))
        #expect(second.first != accurate.requestedLanguages.first)
        #expect(second.first == "hi-IN")
        // Nothing to reorder at the fast level: it has no non-Latin language.
        #expect(ScreenTextRecognitionLevel.fast.secondPassLanguages == nil)
    }

    @Test("A confident first pass does not excuse the second one")
    func secondPassAlwaysRuns() {
        // Measured: a code-switched slide came back from the English-first pass as
        // two lines, both at 1.000, with both Devanagari lines simply absent. So
        // confidence says nothing about omission, and the screen where the second
        // pass matters most is the one a confidence test would skip.
        let confident = [ScreenTextLine(text: "Q3 Platform Review", confidence: 1.0)]
        #expect(ScreenText.needsSecondPass(confident))
        #expect(ScreenText.needsSecondPass([]))
    }

    @Test("Where two passes read the same region, the confident one wins")
    func mergeResolvesOverlapsByConfidence() {
        // The real case: English-first reads a Devanagari line as Latin nonsense at
        // 0.500, Hindi-first reads it correctly at 1.000, and they are the same
        // piece of screen.
        let region = CGRect(x: 0.1, y: 0.5, width: 0.6, height: 0.08)
        let englishFirst = [ScreenTextLine(text: "RORa aR MRA aRE ESIR",
                                          confidence: 0.5, region: region)]
        let hindiFirst = [ScreenTextLine(text: "तिमाही समीक्षा पूरी हुई",
                                        confidence: 1.0, region: region)]
        let merged = ScreenText.merge(passes: [englishFirst, hindiFirst])
        #expect(merged.count == 1)
        #expect(merged.first?.text == "तिमाही समीक्षा पूरी हुई")
    }

    @Test("A line only one pass found at all is kept")
    func mergeKeepsUniqueFindings() {
        // The other half of the code-switched case: the English-first pass misses
        // the Devanagari line entirely rather than misreading it.
        let englishRegion = CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.07)
        let hindiRegion = CGRect(x: 0.1, y: 0.6, width: 0.5, height: 0.07)
        let merged = ScreenText.merge(passes: [
            [ScreenTextLine(text: "Q3 Platform Review", confidence: 1.0,
                            region: englishRegion)],
            [ScreenTextLine(text: "Q3 Platform Review", confidence: 0.5,
                            region: englishRegion),
             ScreenTextLine(text: "तिमाही समीक्षा पूरी हुई", confidence: 1.0,
                            region: hindiRegion)],
        ])
        #expect(merged.count == 2)
        #expect(merged.map(\.text) == ["Q3 Platform Review", "तिमाही समीक्षा पूरी हुई"])
        // Reading order: down the screen. Vision's y runs upward, so the higher
        // region comes first.
        #expect(merged.first?.confidence == 1.0)
    }

    @Test("Merged lines come back in reading order")
    func mergeSortsIntoReadingOrder() {
        func line(_ text: String, y: Double, x: Double = 0.1) -> ScreenTextLine {
            ScreenTextLine(text: text, confidence: 1,
                           region: CGRect(x: x, y: y, width: 0.3, height: 0.06))
        }
        let merged = ScreenText.merge(passes: [[line("third", y: 0.2),
                                              line("first", y: 0.8),
                                              line("second", y: 0.5)]])
        #expect(merged.map(\.text) == ["first", "second", "third"])

        // Two columns on one row read left to right.
        let columns = ScreenText.merge(passes: [[line("right", y: 0.5, x: 0.6),
                                               line("left", y: 0.5, x: 0.1)]])
        #expect(columns.map(\.text) == ["left", "right"])
    }

    @Test("Merging does not need regions to be safe")
    func mergeWithoutRegions() {
        // Only happens in tests, but it must not duplicate or crash.
        let merged = ScreenText.merge(passes: [
            [ScreenTextLine(text: "Deadline", confidence: 0.5)],
            [ScreenTextLine(text: "Deadline", confidence: 1.0),
             ScreenTextLine(text: "Revenue", confidence: 1.0)],
        ])
        #expect(merged.count == 2)
        #expect(merged.first { $0.text == "Deadline" }?.confidence == 1.0)
    }

    @Test("The confidence floor sits between the two measured confidences")
    func floorIsCalibrated() {
        #expect(ScreenText.minimumConfidence > 0.3)
        #expect(ScreenText.minimumConfidence <= 0.5)
    }

    // MARK: What may be claimed about languages

    @Test("Urdu is unsupported at both recognition levels")
    func urduIsNeverClaimed() {
        for level in ScreenTextRecognitionLevel.allCases {
            let supported = level.supportedLanguageIdentifiers
            #expect(!supported.contains { $0.hasPrefix("ur") },
                    "\(level) must not claim Urdu")
            #expect(level.limitation.localizedCaseInsensitiveContains("Urdu"),
                    "\(level) must say plainly that Urdu is not read")
        }
        #expect(ScreenText.urduLimitation.contains("Nastaliq"))
        #expect(ScreenText.urduLimitation.contains("Naskh"))
    }

    @Test("Only the accurate level claims Devanagari, and it is asked for")
    func devanagariClaimMatchesRequest() {
        #expect(ScreenTextRecognitionLevel.accurate.readsDevanagari)
        #expect(ScreenTextRecognitionLevel.accurate.supportedLanguageIdentifiers.contains("hi-IN"))
        #expect(ScreenTextRecognitionLevel.accurate.requestedLanguages.contains("hi-IN"))

        #expect(!ScreenTextRecognitionLevel.fast.readsDevanagari)
        #expect(!ScreenTextRecognitionLevel.fast.supportedLanguageIdentifiers.contains("hi-IN"))
        // Asking a level for a language it does not have fails the whole request
        // rather than degrading, so the fast list must not contain it.
        #expect(!ScreenTextRecognitionLevel.fast.requestedLanguages.contains("hi-IN"))
    }

    @Test("Every requested language is one the level actually supports")
    func requestsAreSatisfiable() {
        for level in ScreenTextRecognitionLevel.allCases {
            for language in level.requestedLanguages {
                #expect(level.supportedLanguageIdentifiers.contains(language),
                        "\(level) asks for \(language) but does not support it")
            }
        }
    }

    @Test("The measured language counts are what the interface promises")
    func measuredCountsHold() {
        #expect(ScreenTextRecognitionLevel.accurate.supportedLanguageIdentifiers.count == 33)
        #expect(ScreenTextRecognitionLevel.fast.supportedLanguageIdentifiers.count == 6)
    }

    // MARK: Availability

    @Test("An unknown verdict uses the level that works rather than waiting")
    func unknownFallsBackToFast() {
        // The first accurate-level attempt costs 15.7 s when it is going to fail,
        // so nothing waits for the verdict.
        #expect(ScreenTextRecognitionAvailability.unknown.level == .fast)
        #expect(ScreenTextRecognitionAvailability.unknown.explanation == nil)
        #expect(ScreenTextRecognitionAvailability.accurateAvailable.level == .accurate)
        let refused = ScreenTextRecognitionAvailability.fastOnly(reason: "e5rtError(13)")
        #expect(refused.level == .fast)
        #expect(refused.explanation?.contains("e5rtError(13)") == true)
    }

    // MARK: Capture scope

    @Test("No capture source is the whole desktop")
    func scopeIsNeverTheDesktop() {
        let sources: [ScreenTextSource] = [
            .meetingApp,
            .application(bundleIdentifier: "com.microsoft.teams2", name: "Microsoft Teams"),
        ]
        for source in sources {
            #expect(source.explanation.localizedCaseInsensitiveContains("nothing else"),
                    "\(source) must say what is not captured")
        }
    }

    @Test("A capture source round-trips through its readable encoding")
    func sourceRoundTrips() throws {
        for source in [ScreenTextSource.meetingApp,
                       .application(bundleIdentifier: "us.zoom.xos", name: "Zoom")] {
            let data = try JSONEncoder().encode(source)
            #expect(try JSONDecoder().decode(ScreenTextSource.self, from: data) == source)
            // Readable in a settings dump rather than a nested single-key object.
            let json = String(decoding: data, as: UTF8.self)
            #expect(json.contains("\"kind\""))
        }
    }

    // MARK: Persistence

    @Test("An entry round-trips, and one written before a field existed still decodes")
    func entryDecodesForwardAndBackward() throws {
        let original = ScreenTextEntry(text: "Deadline: 14 November",
                                       mediaTime: 92.5,
                                       lastSeenMediaTime: 400,
                                       appName: "Keynote",
                                       windowTitle: "Q3.key",
                                       confidence: 0.87,
                                       recognitionLevel: .accurate,
                                       repeatCount: 12,
                                       droppedLineCount: 3)
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(ScreenTextEntry.self, from: data) == original)

        // The minimum an entry can be written as.
        let sparse = #"{"text":"Revenue 412,000","mediaTime":10}"#
        let decoded = try JSONDecoder().decode(ScreenTextEntry.self,
                                               from: Data(sparse.utf8))
        #expect(decoded.text == "Revenue 412,000")
        #expect(decoded.lastSeenMediaTime == 10)
        #expect(decoded.repeatCount == 1)
        #expect(decoded.recognitionLevel == .accurate)
    }

    @Test("A session that never watched the screen is distinguishable from one that found nothing")
    func nilAndEmptyMeanDifferentThings() throws {
        var never = Session(title: "No capture")
        #expect(never.screenText == nil)
        #expect(!never.didCaptureScreenText)

        never.screenText = []
        #expect(never.didCaptureScreenText)

        // And the distinction survives a round trip through session.json.
        let data = try JSONEncoder().encode(never)
        let decoded = try JSONDecoder().decode(Session.self, from: data)
        #expect(decoded.screenText == [])
        #expect(decoded.didCaptureScreenText)
    }

    @Test("A session recorded before screen text existed still decodes")
    func legacySessionDecodes() throws {
        // Exactly the shape the user's 52 existing sessions have: no screenText
        // key at all. Those files are read-only and must keep loading.
        let legacy = """
        {"id":"\(UUID().uuidString)","title":"Recording Sep 9, 03:25",
         "createdAt":"2026-09-09T03:25:00Z","duration":120,
         "timeline":{"spans":[]},"tracks":[],"pauseCount":0,"transcript":[]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let session = try decoder.decode(Session.self, from: Data(legacy.utf8))
        #expect(session.screenText == nil)
        #expect(session.screenTextCost == nil)
        #expect(!session.didCaptureScreenText)
    }

    // MARK: The prompt

    @Test("The prompt section carries the text, the source and both timestamps")
    func promptSectionIsComplete() throws {
        let entries = [
            ScreenTextEntry(text: "Q3 Platform Review\nDeadline: 14 November",
                            mediaTime: 62,
                            lastSeenMediaTime: 400,
                            appName: "Keynote",
                            windowTitle: "Q3.key",
                            recognitionLevel: .accurate),
            ScreenTextEntry(text: "Revenue 412,000",
                            mediaTime: 12,
                            appName: "Keynote",
                            windowTitle: "Q3.key",
                            recognitionLevel: .accurate),
        ]
        let section = try #require(ScreenText.promptSection(for: entries))
        // Ordered by time regardless of the order they were stored in.
        let revenue = try #require(section.range(of: "Revenue 412,000"))
        let review = try #require(section.range(of: "Q3 Platform Review"))
        #expect(revenue.lowerBound < review.lowerBound)
        // Timestamps on the transcript's own clock and format.
        #expect(section.contains("[00:12]"))
        #expect(section.contains("[01:02]"))
        // A span, because that slide was up for over five minutes.
        #expect(section.contains("[06:40]"))
        #expect(section.contains("Keynote — Q3.key"))
        #expect(section.contains("Deadline: 14 November"))
    }

    @Test("No screen text means no prompt section and no briefing")
    func nothingProducesNothing() {
        #expect(ScreenText.promptSection(for: []) == nil)
        #expect(ScreenText.promptBriefing(for: []) == nil)
        let blank = [ScreenTextEntry(text: "   ", mediaTime: 1)]
        #expect(ScreenText.promptSection(for: blank) == nil)
        #expect(ScreenText.promptBriefing(for: blank) == nil)
    }

    @Test("The briefing tells the model nobody said this and how to join the clocks")
    func briefingExplainsItself() throws {
        let entries = [ScreenTextEntry(text: "Deadline: 14 November",
                                       mediaTime: 10,
                                       appName: "Microsoft Teams",
                                       recognitionLevel: .accurate)]
        let briefing = try #require(ScreenText.promptBriefing(for: entries))
        #expect(briefing.localizedCaseInsensitiveContains("nobody spoke"))
        #expect(briefing.contains("same clock"))
        #expect(briefing.contains("Microsoft Teams"))
        // The model has to be warned that OCR is fallible.
        #expect(briefing.localizedCaseInsensitiveContains("recognition errors"))
        // Nothing about missing languages, because this was read accurately.
        #expect(!briefing.contains("Latin-script"))
    }

    @Test("A briefing over fast-level text says the record is incomplete")
    func fastLevelBriefingAdmitsGaps() throws {
        let entries = [ScreenTextEntry(text: "Deadline: 14 November",
                                       mediaTime: 10,
                                       appName: "Microsoft Teams",
                                       recognitionLevel: .fast)]
        let briefing = try #require(ScreenText.promptBriefing(for: entries))
        #expect(briefing.contains("Latin-script"))
        #expect(briefing.localizedCaseInsensitiveContains("absent rather than translated"))
    }

    // MARK: Cost

    @Test("Cost adds up to the figures the feature is justified by")
    func costReportsWhatHappened() {
        var cost = ScreenTextCost()
        cost.captureSeconds = 3600
        cost.framesDelivered = 1800
        cost.framesIdle = 1700
        cost.framesHashed = 100
        cost.framesChanged = 30
        cost.recognitionPasses = 30
        cost.recognitionSeconds = 30 * 0.086
        cost.slowestRecognitionSeconds = 0.14
        cost.fingerprintSeconds = 100 * 0.004
        cost.entriesStored = 18
        cost.entriesFolded = 12
        cost.charactersStored = 14_000

        #expect(abs(cost.meanRecognitionSeconds - 0.086) < 0.0001)
        #expect(cost.bytesPerHour == 14_000)
        // 30 passes out of 1800 delivered frames is the suppression this rests on.
        #expect(cost.suppressionRate > 0.98)
        // And the whole thing is a fraction of a percent of one core.
        #expect(cost.cpuCoreFraction < 0.01)
        #expect(cost.summary.contains("1,800") || cost.summary.contains("1800"))
        #expect(cost.summary.contains("18"))
    }

    @Test("A cost report that has not run says so instead of dividing by zero")
    func emptyCostIsSafe() {
        let cost = ScreenTextCost()
        #expect(cost.bytesPerHour == 0)
        #expect(cost.cpuCoreFraction == 0)
        #expect(cost.suppressionRate == 0)
        #expect(cost.meanRecognitionSeconds == 0)
        #expect(cost.summary.contains("has not run"))
    }
}

/// Screen text has to reach the two places the user actually looks: the search
/// index and the message handed to ChatGPT. Both are covered here rather than in
/// their own suites, because what is being tested is the join between them.
@Suite("Screen text integration")
struct ScreenTextIntegrationTests {

    private func session(withScreenText entries: [ScreenTextEntry],
                         transcript: [TranscriptSegment] = []) -> Session {
        var session = Session(title: "Q3 Review", createdAt: Date(timeIntervalSince1970: 1_000))
        session.transcript = transcript
        session.screenText = entries
        session.duration = 600
        return session
    }

    @Test("A word that was only ever on screen is findable")
    func screenTextIsSearchable() throws {
        let entries = [ScreenTextEntry(text: "Q3 Platform Review\nDeadline: 14 November 2026",
                                       mediaTime: 62,
                                       appName: "Keynote",
                                       windowTitle: "Q3.key",
                                       recognitionLevel: .accurate)]
        var index = TranscriptIndex()
        index.update(session(withScreenText: entries))

        let hits = index.search("deadline november")
        #expect(hits.count == 1)
        let hit = try #require(hits.first)
        #expect(hit.kind == .screen)
        #expect(hit.mediaTime == 62)
        // Nobody said it, so it must not be attributed to a speaker.
        #expect(hit.speaker == .unattributed)
    }

    @Test("Each recognised line is indexed separately")
    func linesAreIndexedIndividually() {
        // Indexing a slide as one blob would make "deadline" and "revenue" match
        // together just because they were on the same slide.
        let entries = [ScreenTextEntry(text: "Deadline: 14 November\nRevenue: 412,000",
                                       mediaTime: 10,
                                       recognitionLevel: .accurate)]
        var index = TranscriptIndex()
        index.update(session(withScreenText: entries))
        #expect(index.lineCount == 2)
        #expect(index.search("deadline revenue").isEmpty)
        #expect(index.search("deadline").count == 1)
    }

    @Test("Speech and screen text are told apart in results")
    func hitsCarryTheirKind() {
        let spoken = TranscriptSegment(text: "the deadline is the fourteenth",
                                       startMediaTime: 30, endMediaTime: 33)
        let onScreen = ScreenTextEntry(text: "Deadline: 14 November",
                                       mediaTime: 62,
                                       recognitionLevel: .accurate)
        var index = TranscriptIndex()
        index.update(session(withScreenText: [onScreen], transcript: [spoken]))

        let hits = index.search("deadline")
        #expect(hits.count == 2)
        #expect(Set(hits.map(\.kind)) == [.speech, .screen])
    }

    @Test("Screen text arriving on its own makes a session stale")
    func screenTextChangesTheFingerprint() {
        // Without folding screen text into the fingerprint, a recording whose
        // slides land after its transcript would never be re-indexed.
        let spoken = TranscriptSegment(text: "let us look at the numbers",
                                       startMediaTime: 1, endMediaTime: 3)
        var withoutScreen = session(withScreenText: [], transcript: [spoken])
        var index = TranscriptIndex()
        index.update(withoutScreen)
        #expect(!index.isStale(withoutScreen))

        withoutScreen.screenText = [ScreenTextEntry(text: "Revenue 412,000", mediaTime: 5)]
        #expect(index.isStale(withoutScreen))
    }

    @Test("A recording with only screen text and no transcript is still indexed")
    func screenTextAloneIsIndexed() {
        // Transcription can be off, or a model missing, and the slides are still
        // worth being able to find.
        let entries = [ScreenTextEntry(text: "Revenue 412,000", mediaTime: 5)]
        var index = TranscriptIndex()
        index.update(session(withScreenText: entries))
        #expect(index.sessionCount == 1)
        #expect(index.search("412,000").count == 1)
    }

    @Test("The index format version was bumped so old indexes rebuild")
    func formatVersionMovedOn() {
        // A version-1 index is complete for speech and missing every screen line,
        // and searching it would report "no results" for a word on a slide.
        #expect(TranscriptIndex.formatVersion >= 2)
    }

    @Test("Screen text reaches the ChatGPT hand-off, fenced and briefed")
    func handoffCarriesScreenText() throws {
        let spoken = TranscriptSegment(text: "the deadline is the fourteenth of November",
                                       startMediaTime: 30, endMediaTime: 34,
                                       localeIdentifier: "en-US")
        let onScreen = ScreenTextEntry(text: "Deadline: 14 November 2026",
                                       mediaTime: 62,
                                       appName: "Keynote",
                                       windowTitle: "Q3.key",
                                       recognitionLevel: .accurate)
        let session = session(withScreenText: [onScreen], transcript: [spoken])
        let handoff = ChatGPTHandoff()
        let plan = handoff.plan(prompt: HandoffPrompt(.combined),
                                session: session,
                                segments: session.transcript,
                                destination: .desktopApp)
        #expect(plan.carriesWholeTranscript)

        guard case .open(let url) = plan.route else {
            Issue.record("expected a short hand-off to travel in the URL")
            return
        }
        let message = try #require(url.absoluteString
            .removingPercentEncoding?
            .replacingOccurrences(of: "codex://new?prompt=", with: ""))
        // Both fences, so the model can tell the two bodies apart.
        #expect(message.contains(ChatGPTHandoff.transcriptOpenFence))
        #expect(message.contains(ScreenText.promptOpenFence))
        #expect(message.contains(ScreenText.promptCloseFence))
        // The text itself, with its timestamp.
        #expect(message.contains("Deadline: 14 November 2026"))
        #expect(message.contains("[01:02]"))
        // And the briefing that says nobody said it.
        #expect(message.localizedCaseInsensitiveContains("nobody spoke"))
    }

    @MainActor
    @Test("Screen text settings survive a relaunch, and default to off")
    func settingsPersist() {
        let suite = "\(NSTemporaryDirectory())scribe.screentext.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = Settings(defaults: defaults)
        // Off until the user says otherwise. Switching it on is what asks for the
        // screen recording grant, and that is not a decision to make for them.
        #expect(!first.screenTextEnabled)
        #expect(first.screenTextSource == .meetingApp)

        first.screenTextEnabled = true
        first.screenTextSource = .application(bundleIdentifier: "com.microsoft.teams2",
                                             name: "Microsoft Teams")
        first.screenTextInterval = 5
        first.screenTextShowsLiveIndicator = false

        let second = Settings(defaults: defaults)
        #expect(second.screenTextEnabled)
        #expect(second.screenTextSource == .application(bundleIdentifier: "com.microsoft.teams2",
                                                       name: "Microsoft Teams"))
        #expect(second.screenTextInterval == 5)
        #expect(!second.screenTextShowsLiveIndicator)
    }

    @MainActor
    @Test("A stored interval of zero is ignored rather than obeyed")
    func degenerateIntervalIsRejected() {
        // Zero would mean a frame every instant, which is the video recorder this
        // feature exists not to be.
        let suite = "\(NSTemporaryDirectory())scribe.screentext.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0.0, forKey: "screenTextInterval")
        #expect(Settings(defaults: defaults).screenTextInterval == 2)
    }

    @Test("A recording with no screen text hands over exactly what it always did")
    func noScreenTextChangesNothing() {
        // The regression that matters: this feature must not alter a single byte
        // of the hand-off for the 52 recordings that predate it.
        let spoken = TranscriptSegment(text: "good morning everyone",
                                       startMediaTime: 0, endMediaTime: 2,
                                       localeIdentifier: "en-US")
        var bare = Session(title: "Standup", createdAt: Date(timeIntervalSince1970: 1_000))
        bare.transcript = [spoken]
        let handoff = ChatGPTHandoff()
        let plan = handoff.plan(prompt: HandoffPrompt(.combined),
                                session: bare,
                                segments: bare.transcript,
                                destination: .desktopApp)
        guard case .open(let url) = plan.route else {
            Issue.record("expected the URL route")
            return
        }
        let message = url.absoluteString.removingPercentEncoding ?? ""
        #expect(!message.contains(ScreenText.promptOpenFence))
        #expect(!message.localizedCaseInsensitiveContains("read off the screen"))
    }

    @Test("Speech and screen text read in one list, in the order they happened")
    func timelineInterleaves() {
        let segments = [
            TranscriptSegment(text: "let us start with the numbers",
                              startMediaTime: 5, endMediaTime: 8),
            TranscriptSegment(text: "as you can see EMEA is up",
                              startMediaTime: 20, endMediaTime: 23),
        ]
        let screen = [
            ScreenTextEntry(text: "Revenue by region", mediaTime: 12),
            ScreenTextEntry(text: "Action items", mediaTime: 40),
        ]
        let rows = ScreenText.timeline(segments: segments, screenText: screen)
        #expect(rows.map(\.mediaTime) == [5, 12, 20, 40])
        guard case .screen = rows[1], case .speech = rows[2] else {
            Issue.record("expected the slide between the two sentences")
            return
        }
    }

    @Test("A slide and the sentence about it share a timestamp, and the slide comes first")
    func slidePrecedesSpeechAtTheSameInstant() {
        // A slide goes up and then somebody talks about it. Putting the speech
        // first would read as a reply to something not yet shown, and this
        // collides most often at the very start of a recording.
        let segments = [TranscriptSegment(text: "here is the plan",
                                          startMediaTime: 0, endMediaTime: 2)]
        let screen = [ScreenTextEntry(text: "The plan", mediaTime: 0)]
        let rows = ScreenText.timeline(segments: segments, screenText: screen)
        guard case .screen = rows.first else {
            Issue.record("expected the slide first")
            return
        }
    }

    @Test("An empty screen entry is not a row")
    func blankScreenTextIsNotShown() {
        let rows = ScreenText.timeline(segments: [],
                                      screenText: [ScreenTextEntry(text: "  \n ", mediaTime: 1)])
        #expect(rows.isEmpty)
    }

    @Test("Screen text goes on the clipboard too when the material is too long")
    func longMaterialKeepsScreenText() throws {
        // The silent-truncation case. A transcript that only just fits, plus
        // slides, must not resolve to "put the transcript on the clipboard and
        // drop the slides".
        let segments = (0..<400).map {
            TranscriptSegment(text: "This is a sentence of the meeting transcript number \($0).",
                              startMediaTime: Double($0) * 3,
                              endMediaTime: Double($0) * 3 + 2,
                              localeIdentifier: "en-US")
        }
        var session = Session(title: "Long meeting", createdAt: Date(timeIntervalSince1970: 1_000))
        session.transcript = segments
        session.screenText = [ScreenTextEntry(text: "Deadline: 14 November 2026",
                                              mediaTime: 62,
                                              appName: "Keynote",
                                              recognitionLevel: .accurate)]
        let plan = ChatGPTHandoff().plan(prompt: HandoffPrompt(.combined),
                                        session: session,
                                        segments: segments,
                                        destination: .web)
        guard case .clipboardThenOpen(_, let clipboard, _) = plan.route else {
            Issue.record("expected the clipboard route for material this long")
            return
        }
        #expect(clipboard.contains("Deadline: 14 November 2026"))
        #expect(clipboard.contains(ScreenText.promptOpenFence))
        #expect(plan.carriesWholeTranscript)
    }
}
