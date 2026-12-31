import Foundation
import Testing
@testable import ScribeCore

/// The prompt that reads the screen text against the transcript.
///
/// The material was already being sent with every hand-off; what this adds is
/// an instruction to use it. So the tests are mostly about when it is offered
/// and what it tells the model to do with two sources that can disagree.
@Suite("Screen prompt")
struct ScreenPromptTests {

    private func entry(_ text: String, at mediaTime: TimeInterval = 0) -> ScreenTextEntry {
        ScreenTextEntry(text: text,
                        mediaTime: mediaTime,
                        lastSeenMediaTime: mediaTime + 4,
                        appName: "Zoom",
                        recognitionLevel: .accurate)
    }

    // MARK: When it is offered

    /// On a recording that never watched the screen this is the combined prompt
    /// plus several paragraphs about slides that do not exist, which is an
    /// invitation to invent some.
    @Test func itIsOfferedOnlyWhenThereIsScreenText() {
        #expect(!PromptKind.offered(hasScreenText: false).contains(.combinedWithScreen))
        #expect(PromptKind.offered(hasScreenText: true).contains(.combinedWithScreen))
    }

    /// Everything that was already there stays, and stays in the same order, so
    /// a menu a user knows does not rearrange itself when a recording happens to
    /// have read the screen.
    @Test func theOtherPromptsAreUnaffectedAndKeepTheirOrder() {
        let without = PromptKind.offered(hasScreenText: false)
        let with = PromptKind.offered(hasScreenText: true)

        #expect(without == [.meetingNotes, .keyTakeaways, .actionItems, .combined])
        #expect(with.filter { $0 != .combinedWithScreen } == without)
        // Appended rather than inserted.
        #expect(with.last == .combinedWithScreen)
    }

    @Test func onlyTheScreenPromptRequiresScreenText() {
        for kind in PromptKind.allCases where kind != .combinedWithScreen {
            #expect(!kind.requiresScreenText)
        }
        #expect(PromptKind.combinedWithScreen.requiresScreenText)
    }

    // MARK: What it asks for

    /// The four things the user asked to be combined, plus the section that
    /// justifies the prompt existing at all.
    @Test func itAsksForSummaryTakeawaysActionsAndTheScreen() {
        let instruction = PromptKind.combinedWithScreen.instruction

        #expect(instruction.contains("**Summary.**"))
        #expect(instruction.contains("**Key takeaways.**"))
        #expect(instruction.contains("**Action items.**"))
        #expect(instruction.contains("**What was shown.**"))
        #expect(instruction.contains("**Screen against speech.**"))
    }

    /// The join is the point. Without the timestamps the two blocks are just
    /// two documents about the same hour.
    @Test func itTellsTheModelToJoinOnTimestamps() {
        let instruction = PromptKind.combinedWithScreen.instruction.lowercased()
        #expect(instruction.contains("same clock"))
        #expect(instruction.contains("timestamp"))
    }

    /// Screen text was displayed, not spoken. Attributing a slide to whoever
    /// was talking at the time is a quotation nobody said.
    @Test func itForbidsAttributingScreenTextToASpeaker() {
        let instruction = PromptKind.combinedWithScreen.instruction.lowercased()
        #expect(instruction.contains("never attribute it to a speaker"))
        #expect(instruction.contains("shown"))
    }

    /// OCR output can be partial or garbled, and the worst outcome is a model
    /// smoothing that into a confident figure nobody wrote.
    @Test func itWarnsThatRecognisedTextCanBeWrong() {
        let instruction = PromptKind.combinedWithScreen.instruction.lowercased()
        #expect(instruction.contains("optical character recognition"))
        #expect(instruction.contains("garble") || instruction.contains("partial"))
        #expect(instruction.contains("do not fill gaps")
                || instruction.contains("rather than reconstructing"))
    }

    @Test func itAsksForWhatWasShownButNeverDiscussed() {
        let instruction = PromptKind.combinedWithScreen.instruction.lowercased()
        #expect(instruction.contains("shown but never discussed"))
        #expect(instruction.contains("discussed but never shown"))
        #expect(instruction.contains("disagree"))
    }

    @Test func itHasATitleAndSubtitleThatMentionTheScreen() {
        #expect(PromptKind.combinedWithScreen.title.lowercased().contains("screen"))
        #expect(PromptKind.combinedWithScreen.subtitle.lowercased().contains("screen")
                || PromptKind.combinedWithScreen.subtitle.lowercased().contains("slide"))
        #expect(!PromptKind.combinedWithScreen.symbolName.isEmpty)
    }

    // MARK: It reaches the message

    /// The instruction has to arrive alongside the screen text block, not
    /// instead of it.
    @Test func theMessageCarriesBothTheInstructionAndTheScreenText() {
        var session = Session(id: UUID(), createdAt: Date())
        session.screenText = [entry("Q3 revenue: 4.2M", at: 12)]
        let segments = [TranscriptSegment(text: "As you can see here, we beat it.",
                                          startMediaTime: 12,
                                          endMediaTime: 14,
                                          localeIdentifier: "en-US")]

        let handoff = ChatGPTHandoff()
        let context = PromptContext(session: session, segments: segments,
                                    scriptPreference: .urduNastaliq)
        let message = handoff.inlineMessage(
            prompt: HandoffPrompt(.combinedWithScreen),
            context: context,
            transcript: "[00:12] As you can see here, we beat it.",
            screenText: ScreenText.promptSection(for: session.screenText ?? []))

        #expect(message.contains("**Screen against speech.**"))
        #expect(message.contains("Q3 revenue: 4.2M"))
        #expect(message.contains(ScreenText.promptOpenFence))
    }
}
