import Foundation
import Testing
@testable import ScribeCore

/// What passes between Scribe and its helper program, and when to refuse it.
@Suite("Deep transcript hand-over")
struct DeepResultTests {

    static let id = UUID()

    func line(_ text: String, _ start: Double = 0) -> TranscriptSegment {
        TranscriptSegment(text: text, startMediaTime: start, endMediaTime: start + 2)
    }

    func result(_ segments: [TranscriptSegment], id: UUID = DeepResultTests.id,
                spans: [SpeechSpan] = [SpeechSpan(start: 0, end: 60, kind: .speech)]) -> DeepResult {
        DeepResult(sessionID: id, segments: segments,
                   people: [SessionPerson(id: "you", isUser: true)], spans: spans,
                   stageSeconds: ["people": 1.5])
    }

    func judge(_ deep: DeepResult, live: [TranscriptSegment]) -> DeepAcceptance.Refusal? {
        if case .failure(let refusal) = DeepAcceptance.judge(live: live, deep: deep, sessionID: Self.id,
                                                             duration: 60) { return refusal }
        return nil
    }

    @Test("A result survives being written and read")
    func resultRoundTrips() throws {
        let original = result([line("ship it")])
        #expect(try DeepResult.read(from: original.encoded()) == original)
    }

    @Test("A result from a different version of the helper is refused, not misread")
    func unknownVersionIsRefused() throws {
        var newer = result([line("ship it")])
        newer.formatVersion = 99
        let data = try newer.encoded()
        #expect(throws: DeepResult.ReadError.unsupportedVersion(99)) { try DeepResult.read(from: data) }
    }

    @Test("Every message fits on one line and comes back the same", arguments: [
        DeepEvent.progress(stage: "echo", fraction: 0.25), .done, .failed(message: "no\nmodel"),
    ])
    func eventsRoundTrip(event: DeepEvent) throws {
        let line = try event.line()
        #expect(!line.contains("\n"))
        #expect(DeepEvent(line: line) == event)
    }

    @Test("Anything else a library prints is ignored", arguments: ["", "ggml_metal_init: loaded", "{\"x\":1}"])
    func noiseIsIgnored(line: String) {
        #expect(DeepEvent(line: line) == nil)
    }

    // MARK: Accepting

    @Test("A normal result is accepted")
    func normalResult() {
        #expect(judge(result([line("we ship the build on friday")]), live: [line("we ship build on friday")]) == nil)
    }

    @Test("Nothing never replaces something")
    func emptyIsRefused() {
        #expect(judge(result([]), live: [line("ship it")]) == .empty)
        #expect(judge(result([line("   ")]), live: [line("ship it")]) == .empty)
    }

    @Test("Another meeting's result is refused")
    func wrongMeetingIsRefused() {
        #expect(judge(result([line("ship it")], id: UUID()), live: []) == .wrongMeeting)
    }

    @Test("A result that stops early or skips a part is refused", arguments: [
        [SpeechSpan(start: 0, end: 40, kind: .speech)],
        [SpeechSpan(start: 5, end: 60, kind: .speech)],
        [SpeechSpan(start: 0, end: 20, kind: .speech), SpeechSpan(start: 30, end: 60, kind: .speech)],
        [],
    ])
    func gapsAreRefused(spans: [SpeechSpan]) {
        #expect(judge(result([line("ship it")], spans: spans), live: []) == .incomplete)
    }

    @Test("Losing a third of the words is refused")
    func fewerWordsAreRefused() {
        let live = [line("one two three four five six seven eight nine ten")]
        #expect(judge(result([line("one two three four five six")]), live: live) == .tooFewWords(live: 10, deep: 6))
        #expect(judge(result([line("one two three four five six seven")]), live: live) == nil)
    }

    @Test("A recording with no live transcript accepts whatever was heard")
    func noLiveTranscript() {
        #expect(judge(result([line("ship it")]), live: []) == nil)
    }
}
