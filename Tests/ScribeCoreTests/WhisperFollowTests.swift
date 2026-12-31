import Foundation
import Testing
@testable import ScribeCore

/// Whisper, a few seconds behind the conversation.
@Suite("WhisperFollow")
struct WhisperFollowTests {
    /// -20 dB is somebody talking and -70 is nobody. One value every tenth of a second.
    static func sound(_ parts: [(Double, Float)]) -> [Float] { parts.flatMap { Array(repeating: $0.1, count: Int(($0.0 * 10).rounded())) } }
    static func cut(_ parts: [(Double, Float)], end: Bool = false) -> Double? { WhisperFollow.cut(sound(parts), hop: 0.1, toTheEnd: end) }

    @Test("It waits for a pause, and for enough to understand")
    func waits() {
        #expect(Self.cut([(3, -20), (0.6, -70), (0.4, -20)]) == nil, "too little yet")
        #expect(Self.cut([(12, -20)]) == nil, "in the middle of a sentence")
        #expect(abs((Self.cut([(9, -20), (0.6, -70), (2, -20)]) ?? 0) - 9.3) < 0.2)
        #expect(abs((Self.cut([(9, -20), (0.6, -70), (3, -20), (0.6, -70), (1, -20)]) ?? 0) - 12.9) < 0.2, "the last pause, not the first")
        #expect((Self.cut([(4.5, -20), (1.6, -70)]) ?? 0) > 4.5, "somebody has finished, so there is no reason to wait")
    }

    @Test("Somebody who never pauses is still written down")
    func endless() {
        let cut = Self.cut([(14, -20), (0.2, -35), (10, -20)])
        #expect(abs((cut ?? 0) - 14.1) < 0.3)
    }

    @Test("At the end everything is read, however little it is")
    func end() {
        #expect(abs((Self.cut([(1.2, -20)], end: true) ?? 0) - 1.2) < 0.001)
        #expect(Self.cut([], end: true) == nil && Self.cut([(0.1, -20)], end: true) == nil)
    }

    static func line(_ text: String, _ start: Double, _ end: Double, engine: String = "apple.en_US", confidence: Double? = 0.8, overridden: Bool = false) -> TranscriptSegment {
        TranscriptSegment(text: text, startMediaTime: start, endMediaTime: end, localeIdentifier: "en_US", confidence: confidence, isLanguageOverridden: overridden, source: .mixed, engineIdentifier: engine)
    }

    @Test("Whisper's lines take the place of the preview, and only where it has read")
    func placing() {
        let preview = [Self.line("send the plan", 0, 2), Self.line("coup in eighties", 2, 4), Self.line("next one", 11, 12)]
        let whisper = [Self.line("Send the plan.", 0.1, 2, engine: "whisper.x"), Self.line("کوئی نئی چیز", 2.1, 4, engine: "whisper.x")]
        let result = WhisperFollow.placing(whisper, over: preview, in: 0...10)
        #expect(result.map(\.text) == ["Send the plan.", "کوئی نئی چیز", "next one"])
    }

    @Test("Words that Whisper passed over stay, and so does what the user settled by hand")
    func nothingLost() {
        let preview = [Self.line("send the plan", 0, 2), Self.line("and call the client today", 5, 8), Self.line("mm", 8.5, 9), Self.line("mine", 0.5, 1.5, overridden: true)]
        let result = WhisperFollow.placing([Self.line("Send the plan.", 0, 2, engine: "whisper.x")], over: preview, in: 0...10)
        #expect(Set(result.map(\.text)) == ["Send the plan.", "and call the client today", "mine"])
        #expect(WhisperFollow.placing([], over: preview, in: 0...10).contains { $0.text == "send the plan" })
    }

    @Test("A preview line that comes late is not written down twice")
    func late() {
        let lines = [Self.line("Send the plan.", 0, 2, engine: "whisper.x")]
        #expect(!WhisperFollow.isWanted(Self.line("send the plan", 0.2, 2), beside: lines, readUpTo: 10))
        #expect(WhisperFollow.isWanted(Self.line("something else entirely here", 4, 6), beside: lines, readUpTo: 10))
        #expect(WhisperFollow.isWanted(Self.line("not read yet", 11, 12), beside: lines, readUpTo: 10))
    }
}
