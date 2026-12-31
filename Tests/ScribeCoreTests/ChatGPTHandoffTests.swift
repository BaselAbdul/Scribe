import Foundation
import Testing
@testable import ScribeCore

@Suite("ChatGPT hand-off")
struct ChatGPTHandoffTests {

    // The same real observed strings the export tests use, rather than invented
    // text: these carry the joining forms and diacritic sequences that actually
    // turn up, which is what percent-encoding has to survive.
    static let nastaliq = "معاف کیجئے مجھے آپ سے ایک ضروری بات کرنی ہے"
    static let devanagari = "यह पुस्तक बहुत रोचक है"
    static let english = "Sorry, I need to talk to you about something important."

    static let createdAt = Date(timeIntervalSince1970: 1_700_000_000)

    let handoff = ChatGPTHandoff()

    // MARK: Fixtures

    func makeSession(title: String = "Weekly Sync",
                     duration: TimeInterval = 445,
                     transcript: [TranscriptSegment] = []) -> Session {
        Session(id: UUID(uuidString: "6B29FC40-CA47-1067-B31D-00DD010662DA")!,
                title: title,
                createdAt: Self.createdAt,
                duration: duration,
                transcript: transcript)
    }

    /// Urdu, English and Hindi, with the Urdu flagged ambiguous — the mixed
    /// case the briefing exists to describe.
    func makeSegments() -> [TranscriptSegment] {
        [
            TranscriptSegment(text: Self.nastaliq,
                              startMediaTime: 12.5,
                              endMediaTime: 17.25,
                              localeIdentifier: "ur_PK",
                              isLanguageAmbiguous: true,
                              source: .microphone),
            TranscriptSegment(text: Self.english,
                              startMediaTime: 18,
                              endMediaTime: 22.75,
                              localeIdentifier: "en_US",
                              source: .systemAudio),
            TranscriptSegment(text: Self.devanagari,
                              startMediaTime: 23,
                              endMediaTime: 26.5,
                              localeIdentifier: "hi_IN",
                              source: .microphone),
        ]
    }

    /// `count` segments of `text`, enough of them to cross a threshold.
    func makeManySegments(_ count: Int, text: String) -> [TranscriptSegment] {
        (0..<count).map { i in
            TranscriptSegment(text: text,
                              startMediaTime: Double(i) * 4,
                              endMediaTime: Double(i) * 4 + 3.5,
                              localeIdentifier: TextScript.classify(text) == .arabic
                                  ? "ur_PK" : "en_US",
                              source: .microphone)
        }
    }

    // MARK: - Prompt construction

    @Test("Every built-in prompt is directive rather than a one-liner")
    func builtInPromptsAreSubstantial() {
        for kind in PromptKind.allCases {
            let instruction = kind.instruction
            // Not a length fetish: the point is that each prompt says what
            // shape the answer takes, which cannot be done in a sentence.
            #expect(instruction.count > 300, "\(kind) instruction is too thin")
            #expect(!instruction.lowercased().hasPrefix("summarize"))
            #expect(!instruction.lowercased().hasPrefix("summarise"))
            #expect(!kind.title.isEmpty)
            #expect(!kind.subtitle.isEmpty)
            #expect(!kind.symbolName.isEmpty)
        }
    }

    @Test("The combined prompt asks for all three parts and forbids dropping detail")
    func combinedPromptCoversItsThreeParts() {
        let instruction = PromptKind.combined.instruction.lowercased()
        // The three parts the automatic hand-off exists to ask for. Checked
        // individually because this is the one prompt nobody chooses at the
        // moment of use, so a part quietly missing from it would go unnoticed.
        #expect(instruction.contains("summary"))
        #expect(instruction.contains("key takeaways"))
        #expect(instruction.contains("meeting notes"))
        // The instruction that makes it safe to send unattended: brevity must
        // not win over completeness.
        #expect(instruction.contains("do not miss key details"))
        #expect(instruction.contains("do not invent"))
    }

    @Test("The automatic hand-off carries the whole transcript and the script briefing")
    func combinedHandoffBriefsTheModelOnScript() {
        // The exact path the automatic pass takes: the combined prompt, a
        // code-switched transcript, and the share sheet.
        let segments = makeSegments()
        let session = makeSession(transcript: segments)
        let plan = handoff.plan(prompt: HandoffPrompt(.combined),
                                session: session,
                                segments: segments,
                                destination: .shareSheet)

        guard case .shareText(let message) = plan.route else {
            Issue.record("a three-segment meeting should go inline, got \(plan.route)")
            return
        }

        // Every language actually spoken reaches the model, in its own script.
        // This is the failure the briefing exists for: a model handed Nastaliq
        // with no explanation summarises only the English and presents that as
        // the whole meeting.
        #expect(message.contains(Self.nastaliq))
        #expect(message.contains(Self.devanagari))
        #expect(message.contains(Self.english))
        #expect(message.contains("Nastaliq"))
        #expect(message.contains("Devanagari"))
        #expect(message.contains("not corruption"))

        // The meeting's date and length, which is the context the user asked
        // the automatic prompt to carry.
        #expect(message.contains("2023"))
        #expect(message.contains("7:25"))       // 445 seconds

        // Nothing shortened, on the route that runs unattended.
        #expect(plan.carriesWholeTranscript)
        #expect(plan.isInline)
    }

    @Test("Action items forbids inventing an owner or a deadline")
    func actionItemsRefusesToGuess() {
        let instruction = PromptKind.actionItems.instruction
        #expect(instruction.contains("unassigned"))
        #expect(instruction.contains("no date"))
        #expect(instruction.lowercased().contains("do not infer"))
        #expect(instruction.contains("Mentioned, not committed"))
    }

    @Test("Meeting notes asks for topics and refuses to add advice")
    func meetingNotesIsStructured() {
        let instruction = PromptKind.meetingNotes.instruction
        #expect(instruction.contains("Organise by topic"))
        #expect(instruction.lowercased().contains("disagreement"))
        #expect(instruction.contains("no next steps") || instruction.contains("no advice"))
    }

    @Test("Key takeaways bounds the count and allows an empty answer")
    func keyTakeawaysIsBounded() {
        let instruction = PromptKind.keyTakeaways.instruction
        #expect(instruction.contains("Three to seven"))
        #expect(instruction.lowercased().contains("nothing significant"))
    }

    @Test("The briefing states the date, the duration and the segment count")
    func briefingCarriesMeetingMetadata() {
        let segments = makeSegments()
        let session = makeSession(duration: 445, transcript: segments)
        let context = PromptContext(session: session, segments: segments)
        let text = context.text

        #expect(context.segmentCount == 3)
        #expect(text.contains("2023"))          // the fixture's recording year
        #expect(text.contains("7:25"))          // 445 seconds
        #expect(text.contains("3 segments"))
        #expect(text.contains("timestamp"))
    }

    @Test("The briefing names the scripts actually present and calls them speech")
    func briefingDescribesCodeSwitching() {
        let segments = makeSegments()
        let session = makeSession(transcript: segments)
        let text = PromptContext(session: session, segments: segments).text

        #expect(text.contains("Nastaliq"))
        #expect(text.contains("Devanagari"))
        #expect(text.contains("code-switched"))
        // The specific failure this defends against: a model deciding the
        // Nastaliq is corruption and quietly summarising only the English.
        #expect(text.contains("not corruption"))
        #expect(text.lowercased().contains("only the english"))
        // The fixture has an ambiguous segment, so the tag caveat belongs.
        #expect(text.contains("coin flip"))
    }

    @Test("An English-only meeting is not told to expect Nastaliq")
    func briefingStaysQuietWhenNothingElseIsPresent() {
        let segments = makeManySegments(3, text: Self.english)
        let session = makeSession(transcript: segments)
        let text = PromptContext(session: session, segments: segments).text

        #expect(!text.contains("Nastaliq"))
        #expect(!text.contains("Devanagari"))
        // Still warned, because this is a code-switched meeting and the router
        // can miss romanized Urdu.
        #expect(text.contains("code-switched"))
        #expect(text.contains("Latin letters"))
    }

    @Test("A romanized Urdu segment still triggers the native-script briefing")
    func briefingFollowsTheTagWhenScriptLagsBehind() {
        // Tagged Urdu but still holding Apple's Latin text, which is the state
        // of every segment until whisper's native-script pass lands.
        let segments = [TranscriptSegment(text: "maaf kijiye mujhe aap se baat karni hai",
                                          startMediaTime: 0,
                                          endMediaTime: 3,
                                          localeIdentifier: "ur_PK")]
        let session = makeSession(transcript: segments)
        let text = PromptContext(session: session, segments: segments).text
        #expect(text.contains("Nastaliq"))
    }

    @Test("Blank segments are left out of the briefing's count")
    func briefingIgnoresSilence() {
        var segments = makeSegments()
        segments.append(TranscriptSegment(text: "   ", startMediaTime: 30, endMediaTime: 31))
        let session = makeSession(transcript: segments)
        #expect(PromptContext(session: session, segments: segments).segmentCount == 3)
    }

    @Test("Hindustani resolves to a register the same way the export labels it")
    func briefingResolvesHindustaniByScript() {
        let segments = [TranscriptSegment(text: Self.nastaliq,
                                          startMediaTime: 0,
                                          endMediaTime: 3,
                                          localeIdentifier: "mul")]
        let session = makeSession(transcript: segments)
        let context = PromptContext(session: session, segments: segments)
        #expect(context.languages == [.urdu])
        #expect(!context.languages.contains(.hindustani))
    }

    @Test("The instruction block is the prompt followed by the briefing")
    func instructionBlockOrdering() {
        let segments = makeSegments()
        let session = makeSession(transcript: segments)
        let context = PromptContext(session: session, segments: segments)
        let block = handoff.instructionBlock(prompt: HandoffPrompt(.actionItems),
                                             context: context)
        let promptIndex = block.range(of: "Extract the commitments")
        let briefingIndex = block.range(of: "Below is the transcript")
        #expect(promptIndex != nil)
        #expect(briefingIndex != nil)
        #expect(promptIndex!.lowerBound < briefingIndex!.lowerBound)
    }

    // MARK: - Custom prompts

    @Test("A custom prompt carries the user's text, not a built-in one")
    func customPromptIsUsed() {
        let custom = CustomPrompt(name: "Risks", text: "List the risks raised.")
        let prompt = HandoffPrompt(custom)
        #expect(prompt.title == "Risks")
        #expect(prompt.instruction == "List the risks raised.")
        #expect(prompt.customPromptID == custom.id)
    }

    @Test("An unnamed prompt gets a name from its first line, cut at a word")
    func derivedNames() {
        #expect(CustomPrompt.derivedName(from: "List the risks") == "List the risks")
        #expect(CustomPrompt.derivedName(from: "  \n ") == "Custom prompt")
        // Multi-line takes the first line only.
        #expect(CustomPrompt.derivedName(from: "First line\nSecond line") == "First line")

        let long = "Identify every commitment made in this conversation and tell me who owns it"
        let name = CustomPrompt.derivedName(from: long)
        #expect(name.hasSuffix("…"))
        #expect(name.count <= 43)
        // Cut between words rather than through one.
        #expect(!name.dropLast().hasSuffix(" "))
        #expect(long.hasPrefix(String(name.dropLast())))
    }

    // MARK: - Encoding

    @Test("Nastaliq survives percent-encoding and decoding unchanged")
    func urduRoundTripsThroughEncoding() {
        let encoded = ChatGPTHandoff.encodeComponent(Self.nastaliq)
        // Every non-ASCII byte must be escaped, or the URL is not a URL.
        let isPureASCII = encoded.allSatisfy(\.isASCII)
        #expect(isPureASCII)
        #expect(encoded.contains("%D8"))
        #expect(encoded.removingPercentEncoding == Self.nastaliq)

        // And through a real URL, which is where a wrong character set would
        // actually bite.
        let url = ChatGPTHandoff.url(destination: .desktopApp, message: Self.nastaliq)
        let query = url?.query(percentEncoded: false)
        #expect(query == "prompt=\(Self.nastaliq)")
    }

    @Test("Devanagari and the bidi isolates survive too")
    func otherScriptsRoundTrip() {
        for text in [Self.devanagari,
                     // The isolates the Markdown renderer inserts: invisible,
                     // load-bearing, and easy to lose in an encoder.
                     "\u{2066}[00:12]\u{2069} \u{2067}\(Self.nastaliq)\u{2069}"] {
            let encoded = ChatGPTHandoff.encodeComponent(text)
            #expect(encoded.removingPercentEncoding == text, "lost \(text.debugDescription)")
        }
    }

    @Test("Characters that would split a query are escaped rather than passed through")
    func queryGrammarCharactersAreEscaped() {
        // A transcript is arbitrary speech, so it has to be treated as hostile
        // to the URL grammar. Anything unescaped here would silently truncate
        // the message at the first ampersand.
        let hostile = "a&b=c+d#e?f/g:h@i one%two"
        let encoded = ChatGPTHandoff.encodeComponent(hostile)
        for character in ["&", "=", "+", "#", "?", "/", ":", "@", " "] {
            #expect(!encoded.contains(character),
                    "\(character) left unescaped in \(encoded)")
        }
        #expect(encoded.removingPercentEncoding == hostile)

        let url = ChatGPTHandoff.url(destination: .desktopApp, message: hostile)
        #expect(url?.query(percentEncoded: false) == "prompt=\(hostile)")
    }

    @Test("Newlines survive, so the fences and the paste marker stay on their own lines")
    func newlinesRoundTrip() {
        let text = "line one\nline two\n\nline four"
        #expect(ChatGPTHandoff.encodeComponent(text).removingPercentEncoding == text)
    }

    @Test("The web route uses the key it was configured with")
    func webQueryKeyIsHonoured() {
        let withQ = ChatGPTHandoff.url(destination: .web, message: "hello", webQueryKey: .q)
        #expect(withQ?.absoluteString == "https://chatgpt.com/?q=hello")
        let withPrompt = ChatGPTHandoff.url(destination: .web, message: "hello",
                                            webQueryKey: .prompt)
        #expect(withPrompt?.absoluteString == "https://chatgpt.com/?prompt=hello")
    }

    // MARK: - The transcript body

    @Test("The transcript comes from the Markdown exporter, isolates included")
    func transcriptReusesTheExporter() {
        let segments = makeSegments()
        let session = makeSession(transcript: segments)
        let transcript = handoff.transcriptMarkdown(segments, session: session)
        let markdown = String(decoding: (try! TranscriptExporter()
            .render(segments, session: session, format: .markdown)), as: UTF8.self)

        #expect(transcript == markdown)
        // The thing a hand-rolled join would have lost.
        #expect(transcript.contains("\u{2066}"))
        #expect(transcript.contains("\u{2067}"))
        #expect(transcript.contains(Self.nastaliq))
        #expect(transcript.contains("[00:12]"))
    }

    // MARK: - Threshold branching

    @Test("A short meeting goes entirely inside the URL")
    func shortTranscriptIsInline() {
        let segments = makeSegments()
        let session = makeSession(transcript: segments)
        let plan = handoff.plan(prompt: HandoffPrompt(.meetingNotes),
                                session: session,
                                segments: segments,
                                destination: .desktopApp)

        #expect(plan.isInline)
        #expect(plan.payloadLength <= plan.inlineLimit)
        #expect(plan.inlineLimit == ChatGPTHandoff.desktopInlineLimit)
        guard case .open(let url) = plan.route else {
            Issue.record("expected an inline open, got \(plan.route)")
            return
        }
        #expect(url.scheme == "codex")
        // The whole transcript really is in there.
        let decoded = url.query(percentEncoded: false) ?? ""
        #expect(decoded.contains(Self.nastaliq))
        #expect(decoded.contains(Self.devanagari))
        #expect(decoded.contains(ChatGPTHandoff.transcriptOpenFence))
        #expect(decoded.contains(ChatGPTHandoff.transcriptCloseFence))
    }

    @Test("Over the limit the transcript goes to the clipboard, whole")
    func longTranscriptFallsBackToTheClipboard() {
        // Enough English to pass the desktop threshold. The URL grows a little
        // faster than the text because of the spaces and the Markdown.
        let segments = makeManySegments(2_400, text: Self.english)
        let session = makeSession(transcript: segments)
        let plan = handoff.plan(prompt: HandoffPrompt(.actionItems),
                                session: session,
                                segments: segments,
                                destination: .desktopApp)

        #expect(!plan.isInline)
        guard case .clipboardThenOpen(let url, let clipboard, let message) = plan.route else {
            Issue.record("expected a clipboard fallback, got \(plan.route)")
            return
        }
        // Nothing lost: the clipboard holds the entire rendered transcript.
        let full = handoff.transcriptMarkdown(segments, session: session)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(clipboard == full)
        #expect(clipboard.count == plan.transcriptLength)
        #expect(plan.carriesWholeTranscript)

        // The URL carries the instruction and the cue, and not the transcript.
        #expect(url.absoluteString.count <= plan.inlineLimit)
        #expect(message.contains(ChatGPTHandoff.pasteMarker))
        #expect(message.contains("Extract the commitments"))
        #expect(message.contains("copied the whole thing"))
        #expect(!message.contains(ChatGPTHandoff.transcriptOpenFence))
        let decoded = url.query(percentEncoded: false) ?? ""
        #expect(decoded.contains(ChatGPTHandoff.pasteMarker))
    }

    @Test("The browser threshold is lower than the app's, and both are honoured")
    func webThresholdIsTighter() {
        #expect(ChatGPTHandoff.webInlineLimit < ChatGPTHandoff.desktopInlineLimit)
        // Half the measured ceiling, because the 64 KiB budget it comes from is
        // shared with the session cookies of a signed-in user.
        #expect(ChatGPTHandoff.webInlineLimit * 2 <= ChatGPTHandoff.measuredWebCeiling)
        #expect(ChatGPTHandoff.desktopInlineLimit * 10 <= ChatGPTHandoff.measuredDesktopCeiling)

        // A transcript that inlines for the app but not for the browser, which
        // is the whole reason the two thresholds are separate.
        let segments = makeManySegments(600, text: Self.english)
        let session = makeSession(transcript: segments)
        let toApp = handoff.plan(prompt: HandoffPrompt(.keyTakeaways), session: session,
                                 segments: segments, destination: .desktopApp)
        let toWeb = handoff.plan(prompt: HandoffPrompt(.keyTakeaways), session: session,
                                 segments: segments, destination: .web)
        #expect(toApp.isInline)
        #expect(!toWeb.isInline)
        #expect(toWeb.payloadLength <= ChatGPTHandoff.webInlineLimit)
    }

    @Test("Urdu crosses the threshold at far fewer characters than English")
    func nastaliqInflatesUnderEncoding() {
        // The reason the plan measures the encoded URL instead of predicting
        // it: each Nastaliq letter is two UTF-8 bytes and becomes six
        // characters of %XX%XX, so the same character count costs roughly six
        // times as much URL.
        let session = makeSession()
        let englishPlan = handoff.plan(prompt: HandoffPrompt(.keyTakeaways),
                                       session: session,
                                       segments: makeManySegments(200, text: Self.english),
                                       destination: .desktopApp)
        let urduPlan = handoff.plan(prompt: HandoffPrompt(.keyTakeaways),
                                    session: session,
                                    segments: makeManySegments(200, text: Self.nastaliq),
                                    destination: .desktopApp)

        // Comparable amounts of text...
        let ratio = Double(urduPlan.transcriptLength) / Double(englishPlan.transcriptLength)
        #expect(ratio > 0.5 && ratio < 1.5)
        // ...but the Urdu URL is several times longer.
        #expect(urduPlan.payloadLength > englishPlan.payloadLength * 2)
    }

    @Test("A transcript right at the limit still inlines")
    func boundaryInlines() {
        // Walks up until the plan flips, then checks the last inline plan was
        // genuinely at the edge rather than the threshold being off by a lot.
        let session = makeSession()
        var lastInline = 0
        var firstFallback = 0
        for count in stride(from: 400, through: 3_000, by: 50) {
            let plan = handoff.plan(prompt: HandoffPrompt(.meetingNotes),
                                    session: session,
                                    segments: makeManySegments(count, text: Self.english),
                                    destination: .desktopApp)
            if plan.isInline {
                lastInline = plan.payloadLength
                #expect(plan.payloadLength <= ChatGPTHandoff.desktopInlineLimit)
            } else if firstFallback == 0 {
                firstFallback = count
                break
            }
        }
        #expect(firstFallback > 0, "never crossed the threshold")
        // The last inline plan should be close under the limit, not miles from
        // it, or the threshold is not being applied where it claims.
        #expect(lastInline > ChatGPTHandoff.desktopInlineLimit - 20_000)
    }

    // MARK: - Share sheet

    @Test("A short transcript shares as text")
    func shareSheetInlinesShortTranscripts() {
        let segments = makeSegments()
        let session = makeSession(transcript: segments)
        let plan = handoff.plan(prompt: HandoffPrompt(.meetingNotes),
                                session: session,
                                segments: segments,
                                destination: .shareSheet)
        #expect(plan.isInline)
        guard case .shareText(let message) = plan.route else {
            Issue.record("expected shared text, got \(plan.route)")
            return
        }
        #expect(message.contains(Self.nastaliq))
        #expect(message.contains("Organise by topic"))
    }

    @Test("A long transcript shares as a file, with the whole thing in it")
    func shareSheetAttachesLongTranscripts() {
        let segments = makeManySegments(600, text: Self.english)
        let session = makeSession(title: "Board Review", transcript: segments)
        let plan = handoff.plan(prompt: HandoffPrompt(.actionItems),
                                session: session,
                                segments: segments,
                                destination: .shareSheet)

        #expect(!plan.isInline)
        guard case .shareFile(let message, let fileName, let contents) = plan.route else {
            Issue.record("expected a shared file, got \(plan.route)")
            return
        }
        #expect(fileName == "Board Review.txt")
        #expect(contents.count == plan.transcriptLength)
        #expect(contents == handoff.transcriptMarkdown(segments, session: session)
            .trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(message.contains("Board Review.txt"))
        #expect(message.contains("Extract the commitments"))
        #expect(plan.carriesWholeTranscript)
    }

    @Test("A Nastaliq title still yields a usable file name")
    func fileNameSurvivesNastaliqTitles() {
        let session = makeSession(title: Self.nastaliq)
        let name = ChatGPTHandoff.transcriptFileName(for: session)
        #expect(name.hasSuffix(".txt"))
        #expect(name.utf8.count <= 255)
        #expect(!name.contains("/"))
    }

    // MARK: - The guarantee

    @Test("No route this type can produce shortens the transcript")
    func nothingIsEverSilentlyTruncated() {
        let session = makeSession()
        // Across both scripts, every destination, and sizes either side of
        // every threshold.
        for text in [Self.english, Self.nastaliq] {
            for count in [1, 40, 600, 2_400] {
                let segments = makeManySegments(count, text: text)
                let full = handoff.transcriptMarkdown(segments, session: session)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                for destination in HandoffDestination.allCases {
                    let plan = handoff.plan(prompt: HandoffPrompt(.meetingNotes),
                                            session: session,
                                            segments: segments,
                                            destination: destination)
                    #expect(plan.carriesWholeTranscript)
                    #expect(plan.transcriptLength == full.count)
                    #expect(!plan.explanation.isEmpty)

                    let carried: String
                    switch plan.route {
                    case .open(let url):
                        carried = url.query(percentEncoded: false) ?? ""
                    case .shareText(let message):
                        carried = message
                    case .clipboardThenOpen(_, let clipboard, _):
                        carried = clipboard
                    case .shareFile(_, _, let contents):
                        carried = contents
                    }
                    #expect(carried.contains(full),
                            "\(destination) with \(count)×\(text.prefix(8)) lost transcript text")
                }
            }
        }
    }

    @Test("A fallback plan says why, in words the user can act on")
    func fallbackExplainsItself() {
        let segments = makeManySegments(2_400, text: Self.english)
        let session = makeSession(transcript: segments)
        let plan = handoff.plan(prompt: HandoffPrompt(.meetingNotes),
                                session: session,
                                segments: segments,
                                destination: .desktopApp)
        #expect(plan.explanation.contains("clipboard"))
        #expect(plan.explanation.contains("Nothing has been shortened"))
        // The count is stated, so the user can judge it.
        #expect(plan.explanation.contains(","))
    }

    @Test("An inline plan does not promise to press send")
    func inlinePlanIsHonestAboutSending() {
        let segments = makeSegments()
        let session = makeSession(transcript: segments)
        let plan = handoff.plan(prompt: HandoffPrompt(.keyTakeaways),
                                session: session,
                                segments: segments,
                                destination: .desktopApp)
        // No URL scheme can auto-send, so the interface must not imply one can.
        #expect(plan.explanation.lowercased().contains("you still press send"))
    }

    // MARK: - Destinations

    @Test("A bare URL exists for every destination")
    func bareURLs() {
        #expect(ChatGPTHandoff.bareURL(destination: .desktopApp).absoluteString
                == "codex://new")
        #expect(ChatGPTHandoff.bareURL(destination: .web).absoluteString
                == "https://chatgpt.com/")
    }

    @Test("The preferred destination is the share sheet on iOS and never nothing")
    func preferredDestinationDegrades() {
        let preferred = ChatGPTHandoff.preferredDestination
        #if os(macOS)
        // Either is correct depending on whether the app is installed; what
        // matters is that it never resolves to the share sheet on a Mac.
        #expect(preferred == .desktopApp || preferred == .web)
        #expect((preferred == .desktopApp) == ChatGPTHandoff.isDesktopAppAvailable)
        #else
        #expect(preferred == .shareSheet)
        #endif
    }

    @Test("An empty transcript still produces something openable")
    func emptyTranscriptIsNotACrash() {
        let session = makeSession()
        let plan = handoff.plan(prompt: HandoffPrompt(.meetingNotes),
                                session: session,
                                segments: [],
                                destination: .desktopApp)
        #expect(plan.transcriptLength >= 0)
        guard case .open(let url) = plan.route else {
            Issue.record("expected an inline open, got \(plan.route)")
            return
        }
        #expect(url.scheme == "codex")
    }

    // MARK: Claude

    static func meeting(_ letters: Int) -> Session {
        Session(title: "T", duration: 60, tracks: [], transcript: [TranscriptSegment(text: String(repeating: "a", count: letters), startMediaTime: 1, endMediaTime: 2, source: .mixed)])
    }

    /// Claude keeps the first 14,336 characters of a link and drops the rest without a
    /// word, so what counts is the length of the message and not of the link.
    @Test("Claude is given the whole message in the link while it fits, and by clipboard when it does not")
    func claudeLimit() throws {
        let handoff = ChatGPTHandoff(), prompt = HandoffPrompt(.meetingNotes)
        func plan(_ letters: Int) -> HandoffPlan { let one = Self.meeting(letters); return handoff.plan(prompt: prompt, session: one, segments: one.transcript, destination: .claudeApp) }
        guard case .open(let url) = plan(3_000).route else { Issue.record("a short meeting should fit"); return }
        #expect(url.scheme == "claude" && url.host() == "claude.ai" && url.path() == "/new")
        let message = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value)
        #expect(message.contains(String(repeating: "a", count: 3_000)) && message.count <= 12_000)
        let long = plan(20_000)
        guard case .clipboardThenOpen(let short, let clipboard, _) = long.route else { Issue.record("a long meeting must not be cut"); return }
        #expect(clipboard.contains(String(repeating: "a", count: 20_000)) && !long.isInline)
        #expect((URLComponents(url: short, resolvingAgainstBaseURL: false)?.queryItems?.first?.value?.count ?? .max) <= 12_000)
    }

    @Test("Urdu reaches Claude letter for letter")
    func claudeUrdu() throws {
        let url = try #require(ChatGPTHandoff.url(destination: .claudeApp, message: Self.nastaliq))
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == Self.nastaliq)
    }

    @Test("Each assistant is named for what it is")
    func names() {
        #expect(HandoffDestination.claudeApp.assistant == "Claude" && HandoffDestination.web.assistant == "ChatGPT" && HandoffDestination.desktopApp.assistant == "ChatGPT")
    }

    @Test("Asking what was missed sends the list, so that it can be checked against")
    func secondOpinion() {
        let prompt = HandoffPrompt.secondOpinion(["commitment: Send the plan", "decision: Ship on Monday"])
        #expect(prompt.instruction.contains("- commitment: Send the plan") && prompt.instruction.contains("exact words") && prompt.instruction.contains("JSON"))
    }
}
