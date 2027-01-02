import Foundation
import Testing
@testable import ScribeCore

/// Whisper writes the words. These are the few times when it must not.
@Suite("WhisperWords")
struct WhisperWordsTests {

    @Test("Whisper's words replace the quick ones", arguments: [
        ("I will send the revised plan by Thursday.", "i will send the revised plan by thursday", 2.5),
        // It hears more than the preview did, which is what it is for.
        ("The Kubernetes rollout is on Monday, not on Friday.", "the cooper natives rollout is on", 3),
        ("Thank you.", "thank you", 0.8), ("Okay.", "ok", 0.5),
    ])
    func used(_ whisper: String, _ quick: String, _ seconds: Double) {
        #expect(WhisperWords.judge(whisper, against: quick, seconds: seconds) == .use)
    }

    @Test("Silence that Whisper filled with a thank you is not speech", arguments: ["Thank you.", "Thanks for watching!", "Thank you very much.", "you", "Bye."])
    func invented(_ whisper: String) {
        #expect(WhisperWords.judge(whisper, against: "so the budget", seconds: 1.4) == .keep)
        #expect(WhisperWords.judge(whisper, against: "", seconds: 1.4) == .keep)
    }

    @Test("Nothing heard, a stuck phrase, half the words, or more than anybody can say: it is asked again", arguments: [
        ("", "we should call the client tomorrow", 2.5),
        ("the plan the plan the plan the plan the plan", "the plan is ready", 3),
        ("We should.", "we should call the client tomorrow about the new contract terms", 5),
        ("one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen", "one two", 1.2),
    ])
    func again(_ whisper: String, _ quick: String, _ seconds: Double) {
        #expect(WhisperWords.judge(whisper, against: quick, seconds: seconds) == .askAgain)
    }

    @Test("With no preview to compare with, only its own faults count")
    func alone() {
        #expect(WhisperWords.judge("We should call them.", against: nil, seconds: 2) == .use)
        #expect(WhisperWords.judge("میں کل کر دوں گا", against: nil, seconds: 2) == .use)
        #expect(WhisperWords.judge("ہاں ہاں ہاں ہاں ہاں ہاں ہاں ہاں ہاں ہاں", against: nil, seconds: 3) == .askAgain)
    }

    /// Two words for twenty-four seconds of somebody talking.
    @Test("Far too few words for the time is noticed, and a short answer is not")
    func tooLittle() {
        #expect(WhisperWords.isTooLittle("Okay so", seconds: 23.8) && WhisperWords.isTooLittle("", seconds: 8) && WhisperWords.isTooLittle("یہ ہے", seconds: 15))
        #expect(!WhisperWords.isTooLittle("Okay.", seconds: 1.4) && !WhisperWords.isTooLittle("I will send it to you tomorrow morning then", seconds: 7))
    }

    @Test("A Mac starts out with Whisper")
    @MainActor func standard() throws {
        let name = "\(NSTemporaryDirectory())whisper-default-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #if os(macOS)
        #expect(Settings(defaults: defaults).transcriptionEngine == .whisperOnly)
        #endif
        defaults.set("dualRouted", forKey: "transcriptionEngine")
        #expect(Settings(defaults: defaults).transcriptionEngine == .dualRouted)
    }
}
