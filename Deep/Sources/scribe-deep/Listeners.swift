import Foundation
import IndicSpeech
import ScribeCore
import ScribeTranscribe

/// Something that can turn a piece of audio into text.
protocol Listener: Sendable {
    var name: String { get }
    func listen(_ utterance: Utterance, as language: TranscriptLanguage) async throws -> Witness?
}

extension Utterance {
    /// "Haan", "okay", "no problem": about two in five of what people say.
    var isShort: Bool { duration < 1.8 }
}

struct WhisperListener: Listener {
    let name = "whisper"
    let engine: WhisperEngine
    let vocabulary: Vocabulary

    func listen(_ utterance: Utterance, as language: TranscriptLanguage) async throws -> Witness? { try await listen(utterance, as: language, isSecond: false) }

    /// - Parameter isSecond: a short piece, only to be held against a better reading. Then it
    ///   looks at the piece and not at the whole half minute, which takes a third of the time.
    ///   On longer ones it hears clearly worse that way.
    func listen(_ utterance: Utterance, as language: TranscriptLanguage, isSecond: Bool) async throws -> Witness? {
        // Retried once without a prompt, because the prompt is the commonest
        // reason for whisper to get stuck.
        for prompt in [prompt(for: language, duration: utterance.duration), nil] {
            let run = try await engine.transcribe(utterance, language: language, priorContext: prompt,
                                                  // A word or two is not worth a look at half a minute.
                                                  // On whole sentences the full look hears far better.
                                                  useFullEncoderContext: !utterance.isShort && !isSecond)
            let lines = TranscriptionCoordinator.strippingPromptEcho(run.segments, prompt: prompt)
            let text = lines.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return nil }
            if SpeechLoop.isStuck(text) { continue }
            let sure = lines.compactMap(\.confidence)
            return Witness(engine: name, language: language, text: text,
                           confidence: sure.isEmpty ? nil : sure.reduce(0, +) / Double(sure.count))
        }
        return nil
    }

    /// The user's own words, then a sentence that fixes the script. The anchor has
    /// to come last: that is where `strippingPromptEcho` looks for it.
    private func prompt(for language: TranscriptLanguage, duration: TimeInterval) -> String? {
        guard duration >= 1.2 else { return nil }
        let anchor: String? = switch language {
        case .urdu, .hindustani: "یہ ایک اردو گفتگو ہے۔"
        case .hindi: "यह एक हिन्दी बातचीत है।"
        case .english: nil
        }
        let parts = [vocabulary.promptFragment(for: language), anchor].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

struct IndicListener: Listener {
    let name = "indic"
    let engine: IndicConformerEngine

    func listen(_ utterance: Utterance, as language: TranscriptLanguage) async throws -> Witness? {
        guard language != .english else { return nil }
        let heard = try await engine.transcribe(audio: utterance.samples, language: language == .hindi ? .hindi : .urdu)
        guard !heard.words.isEmpty, !SpeechLoop.isStuck(heard.text) else { return nil }
        return Witness(engine: name, language: language, text: heard.text,
                       confidence: heard.words.reduce(0) { $0 + $1.confidence } / Double(heard.words.count))
    }
}
