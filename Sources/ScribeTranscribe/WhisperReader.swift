import Foundation
import ScribeCore

/// Reads a saved recording with Whisper and nothing else.
///
/// While somebody is talking, a line has to be guessed at before the next one is said.
/// A saved recording has no such hurry. It is cut where people pause, so that every
/// sentence is heard whole, nothing audible is passed over because another recogniser
/// did not notice it, and Whisper gets its full half minute of attention for each piece.
struct WhisperReader: Sendable {
    let engine: WhisperEngine
    let detector: AcousticLanguageIdentifier?
    let vocabulary: Vocabulary
    let script: ScriptPreference
    let source: AudioSource

    static let hop = 0.02

    /// Set when the user has said which language this is.
    var pinned: TranscriptLanguage?
    /// What another recogniser wrote for the same moment, which knows no Urdu and spells
    /// what it hears in English. Only its sound is used.
    var witness: @Sendable (ClosedRange<TimeInterval>) -> String = { _ in "" }

    /// - Parameter start: when in the recording these samples begin.
    func read(_ samples: [Float], from start: TimeInterval = 0, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [TranscriptSegment] {
        let rate = TranscriptionAudioFormat.sampleRate, duration = Double(samples.count) / rate
        func sound(_ range: ClosedRange<TimeInterval>) -> [Float] {
            Array(samples[max(0, Int(range.lowerBound * rate))..<max(0, min(samples.count, Int(range.upperBound * rate)))])
        }
        let loudness = Self.loudness(samples)
        var pieces: [(piece: PlannedUtterance, english: Double?)] = []
        for piece in UtterancePlan.make(turns: [], loudness: loudness, hop: Self.hop, duration: duration, source: source).utterances {
            let windows = try await windows(of: piece, sound)
            for cut in LanguageCuts.split(piece, windows: windows, loudness: loudness, hop: Self.hop) {
                for (part, english) in try await settled(cut, windows: windows, loudness: loudness, duration: duration, sound) {
                    // Half a sentence is heard worse than a whole one. Only within one
                    // language, and only when that is certain on both sides.
                    if let last = pieces.last, let before = last.english, before == english,
                       part.start - last.piece.end <= 1, part.end - last.piece.start <= Self.longest {
                        pieces[pieces.count - 1] = (PlannedUtterance(start: last.piece.start, end: part.end, speakerID: nil, source: source), before)
                    } else { pieces.append((part, english)) }
                }
            }
            progress(0.2 * piece.end / duration)
        }
        var lines: [TranscriptSegment] = []
        // What a cough or a "hm" is in cannot be told. It is most likely what was spoken just
        // before.
        var before = 0.5
        for (index, (piece, heard)) in pieces.enumerated() {
            let english = heard ?? 0.5 + (before - 0.5) / 2
            if let heard { before = heard }
            try Task.checkCancellation()
            lines += try await read(piece, english: english, loudness: loudness, duration: duration, start: start, sound)
            progress(0.2 + 0.8 * Double(index + 1) / Double(pieces.count))
        }
        return lines
    }

    /// From here on it is English.
    ///
    /// Set by a real meeting in Urdu, Hindi and English, against the lines on which two
    /// unrelated recognisers agreed. Every stretch in English was at 0.95 or more, and every
    /// one from 0.3 to 0.92 was not in English. People who mix languages are often taken to be
    /// speaking the one that Whisper knows best.
    private static let isEnglish = 0.95

    /// 1 for English and 0 for not. What is just short of English is read both ways.
    private static func decided(_ english: Double) -> Double { english >= isEnglish ? 1 : english >= 0.7 ? 0.7 : 0 }

    /// Whisper looks at half a minute whatever it is given, so a longer piece costs no more
    /// than a short one, and it hears a sentence better with the one before it.
    private static let longest: TimeInterval = 15

    /// The language of a piece, in smaller pieces where it is not one.
    ///
    /// The small detector is quick and takes English with an accent for Urdu. So it is
    /// believed when it is certain of English, and otherwise the large model is asked.
    private func settled(_ piece: PlannedUtterance, windows: [LanguageCuts.Window], loudness: [Float], duration: TimeInterval, _ sound: (ClosedRange<TimeInterval>) -> [Float]) async throws -> [(PlannedUtterance, Double?)] {
        try Task.checkCancellation()
        if let pinned { return [(piece, pinned == .english ? 1 : 0)] }
        let samples = sound(piece.audioRange(within: duration))
        if let small = try? await detector?.identify(samples: samples, startMediaTime: 0), small.englishProbability >= 0.95, small.familyMass >= 0.8 { return [(piece, 1)] }
        guard let english = try await english(samples) else { return [(piece, nil)] }
        let isMixed = (0.3..<0.99).contains(english) || english >= 0.99 && LanguageCuts.english(windows, in: piece.start...piece.end).map((0.25...0.75).contains) == true
        if isMixed, let (first, second) = LanguageCuts.halves(piece, loudness: loudness, hop: Self.hop) {
            return try await settled(first, windows: windows, loudness: loudness, duration: duration, sound) + settled(second, windows: windows, loudness: loudness, duration: duration, sound)
        }
        return [(piece, Self.decided(english))]
    }

    /// Reads one piece, and reads it again in halves if there is far too little in the
    /// answer.
    ///
    /// Given a long piece from a noisy room, Whisper now and then writes the first few words
    /// and stops, and is confident about it. Nothing else would show that the rest is
    /// missing.
    private func read(_ piece: PlannedUtterance, english: Double, loudness: [Float], duration: TimeInterval, start: TimeInterval, _ sound: (ClosedRange<TimeInterval>) -> [Float]) async throws -> [TranscriptSegment] {
        try Task.checkCancellation()
        let range = piece.audioRange(within: duration)
        let whole = try await words(of: Utterance(samples: sound(range), startMediaTime: start + range.lowerBound, source: source), english: english)
        guard WhisperWords.isTooLittle(whole.map(\.text).joined(separator: " "), seconds: piece.end - piece.start), let (first, second) = LanguageCuts.halves(piece, loudness: loudness, hop: Self.hop) else { return whole }
        var halves: [TranscriptSegment] = []
        for half in [first, second] {
            // In its own language, which may be what went wrong.
            let own = try await self.english(sound(half.audioRange(within: duration))).map(Self.decided) ?? english
            halves += try await read(half, english: own, loudness: loudness, duration: duration, start: start, sound)
        }
        return WhisperWords.count(halves.map(\.text).joined(separator: " ")) > WhisperWords.count(whole.map(\.text).joined(separator: " ")) ? halves : whole
    }

    /// How likely this is to be English and not Urdu or Hindi. `nil` for neither.
    private func english(_ samples: [Float]) async throws -> Double? {
        if let pinned { return pinned == .english ? 1 : 0 }
        let odds = try await engine.languageOdds(samples), all = odds.english + odds.hindustani
        return all >= 0.3 ? odds.english / all : nil
    }

    /// The language every half second, by the small quick detector. Without it a piece is
    /// taken to be in one language.
    private func windows(of piece: PlannedUtterance, _ sound: (ClosedRange<TimeInterval>) -> [Float]) async throws -> [LanguageCuts.Window] {
        guard let detector, pinned == nil, piece.end - piece.start >= 2.5 else { return [] }
        var windows: [LanguageCuts.Window] = [], start = piece.start
        while start + 1.5 <= piece.end + 0.01 {
            let end = min(piece.end, start + 1.5), verdict = try? await detector.identify(samples: sound(start...end), startMediaTime: start)
            let family: LanguageRouter.Family? = verdict.flatMap { $0.familyMass < 0.5 ? nil : $0.englishProbability >= 0.7 ? .english : $0.englishProbability <= 0.3 ? .hindustani : nil }
            windows.append(.init(start: start, end: end, family: family))
            start += 0.5
        }
        return windows
    }

    private func words(of utterance: Utterance, english: Double) async throws -> [TranscriptSegment] {
        let native = pinned.map { $0 == .english ? script.fallbackLanguage : $0 } ?? script.fallbackLanguage
        // Told the wrong language, Whisper translates, and is confident about it. So both
        // are asked for when it is not clear which this is.
        let languages: [TranscriptLanguage] = english == 1 ? [.english] : english == 0 ? [native] : english >= 0.5 ? [.english, native] : [native, .english]
        guard languages.count > 1 else { return try await hear(utterance, as: languages[0]) ?? [] }
        var best: (lines: [TranscriptSegment], score: Double)?
        let other = SoundSkeleton.make(witness(utterance.startMediaTime...utterance.endMediaTime))
        for language in languages {
            guard let lines = try await hear(utterance, as: language), !lines.isEmpty else { continue }
            let score = ReadingScore.of(lines.map(\.text).joined(separator: " "), confidence: lines.compactMap(\.confidence), language: language == .english ? english : 1 - english, seconds: utterance.duration, other: other)
            if best == nil || score > best!.score { best = (lines, score) }
        }
        return best?.lines ?? []
    }

    private func hear(_ utterance: Utterance, as language: TranscriptLanguage) async throws -> [TranscriptSegment]? {
        for prompt in [Self.prompt(for: language, vocabulary: vocabulary, seconds: utterance.duration), nil] {
            let run = try await engine.transcribe(utterance, language: language, priorContext: prompt, useFullEncoderContext: utterance.duration >= 1.8)
            let lines = TranscriptionCoordinator.strippingPromptEcho(run.segments, prompt: prompt)
            if WhisperWords.judge(lines.map(\.text).joined(separator: " "), against: nil, seconds: utterance.duration) == .use { return lines }
        }
        return nil
    }

    /// The user's own words, then a sentence that fixes the script. The sentence comes
    /// last, because that is where `strippingPromptEcho` looks for it.
    static func prompt(for language: TranscriptLanguage, vocabulary: Vocabulary, seconds: TimeInterval) -> String? {
        guard seconds >= 1.2 else { return nil }
        let anchor: String? = switch language {
        case .urdu, .hindustani: "یہ ایک اردو گفتگو ہے۔"
        case .hindi: "यह एक हिन्दी बातचीत है।"
        case .english: nil
        }
        let parts = [vocabulary.promptFragment(for: language), anchor].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Decibels, one value every `hop` seconds.
    static func loudness(_ samples: [Float]) -> [Float] {
        let size = Int(TranscriptionAudioFormat.sampleRate * hop)
        return samples.withUnsafeBufferPointer { buffer in
            (0..<buffer.count / size).map { index in
                var energy: Float = 0
                for at in index * size..<(index + 1) * size { energy += buffer[at] * buffer[at] }
                return 10 * log10(max(energy / Float(size), 1e-12))
            }
        }
    }
}
