import Foundation
import ScribeCore

/// Measures a language-ID model's accuracy and cost on short windows.
///
/// The whole approach rests on an assumption that had to be checked rather
/// than believed: whisper's mel frontend is built around a fixed 30 s window,
/// and a 1.5 s window is 1.5 s of speech followed by 28.5 s of zero padding.
/// Whether the language posterior survives that is an empirical question, and
/// it is the main technical risk in replacing Apple's confidence signal. This
/// answers it by sweeping window length against a clip whose true language
/// boundaries are known.
///
/// Lives in the shipping target rather than in a scratch script so the numbers
/// quoted in the code's own comments can be re-derived on demand.
public struct LanguageIDCalibration: Sendable {

    /// A stretch of audio whose language is known.
    public struct Span: Sendable {
        public let language: String
        public let start: TimeInterval
        public let end: TimeInterval

        public init(language: String, start: TimeInterval, end: TimeInterval) {
            self.language = language
            self.start = start
            self.end = end
        }

        /// English or Hindustani. Urdu and Hindi collapse together because
        /// that is the only distinction an acoustic model is being asked for.
        var family: String { language == "english" ? "english" : "hindustani" }
    }

    public struct WindowResult: Sendable {
        public let start: TimeInterval
        public let end: TimeInterval
        public let truth: String?
        public let predicted: String
        public let englishProbability: Double
        public let familyMass: Double
        public let topCode: String
        public let topProbability: Double
        public let inferenceSeconds: Double
        public let energy: Double
        public let rankedSummary: String
        /// What the call would have been counting only `hi` and `ur` as
        /// Hindustani, for the grouping ablation.
        public let narrowPrediction: String

        public var isCorrect: Bool? {
            guard let truth else { return nil }
            return truth == predicted
        }
    }

    public struct Sweep: Sendable {
        public let modelID: String
        public let windowSeconds: Double
        public let results: [WindowResult]

        /// Windows with an unambiguous label, which is what accuracy is over.
        public var labelled: [WindowResult] { results.filter { $0.truth != nil } }

        public func accuracy(for truth: String) -> (correct: Int, total: Int) {
            let subset = labelled.filter { $0.truth == truth }
            return (subset.filter { $0.isCorrect == true }.count, subset.count)
        }

        public var overallAccuracy: Double {
            let subset = labelled
            guard !subset.isEmpty else { return 0 }
            return Double(subset.filter { $0.isCorrect == true }.count) / Double(subset.count)
        }

        /// Smallest margin by which a correct window was correct, over the
        /// labelled set. A sweep can be 100% accurate on a knife edge, and that
        /// is a different thing from being 100% accurate with room to spare.
        public var worstCorrectMargin: Double {
            labelled.filter { $0.isCorrect == true }
                .map { $0.truth == "english" ? $0.englishProbability : 1 - $0.englishProbability }
                .min() ?? 0
        }

        public var inferenceSecondsSorted: [Double] {
            results.map(\.inferenceSeconds).sorted()
        }

        public func percentile(_ fraction: Double) -> Double {
            let sorted = inferenceSecondsSorted
            guard !sorted.isEmpty else { return 0 }
            let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * fraction).rounded())))
            return sorted[index]
        }
    }

    /// Fraction of a window that must fall inside one language's span for the
    /// window to count as labelled.
    ///
    /// Windows straddling a switch are excluded from accuracy on purpose: they
    /// genuinely contain both languages, so neither answer is wrong and scoring
    /// them would measure the clip's editing rather than the model.
    private static let labelPurity = 0.85

    public static func sweep(samples: [Float],
                             spans: [Span],
                             identifier: AcousticLanguageIdentifier,
                             modelID: String,
                             windowSeconds: Double,
                             hopSeconds: Double = 0.25) async throws -> Sweep {
        let rate = TranscriptionAudioFormat.sampleRate
        let windowSamples = Int(windowSeconds * rate)
        let hopSamples = Int(hopSeconds * rate)
        guard windowSamples > 0, hopSamples > 0, samples.count >= windowSamples else {
            return Sweep(modelID: modelID, windowSeconds: windowSeconds, results: [])
        }

        var results: [WindowResult] = []
        var offset = 0
        while offset + windowSamples <= samples.count {
            let window = Array(samples[offset..<(offset + windowSamples)])
            let start = Double(offset) / rate
            let end = start + windowSeconds
            let energy = AcousticLanguageIdentifier.speechEnergy(window)
            offset += hopSamples

            // The live path gates on this too, so calibrating through the gate
            // rather than around it measures what will actually run.
            guard energy >= AcousticLanguageIdentifier.silenceEnergyThreshold else { continue }

            let detail = try await identifier.detailedIdentify(samples: window, startMediaTime: start)
            let verdict = detail.verdict
            let ranked = detail.ranked.prefix(4)
                .map { String(format: "%@=%.2f", $0.code, $0.probability) }
                .joined(separator: " ")
            let byCode = Dictionary(detail.ranked.map { ($0.code, $0.probability) },
                                    uniquingKeysWith: { first, _ in first })
            let narrowHindustani = (byCode["hi"] ?? 0) + (byCode["ur"] ?? 0)
            let narrowEnglish = byCode["en"] ?? 0
            results.append(WindowResult(
                start: start,
                end: end,
                truth: truth(forWindow: start...end, spans: spans),
                predicted: verdict.englishProbability >= 0.5 ? "english" : "hindustani",
                englishProbability: verdict.englishProbability,
                familyMass: verdict.familyMass,
                topCode: verdict.topLanguageCode,
                topProbability: verdict.topLanguageProbability,
                inferenceSeconds: verdict.inferenceSeconds,
                energy: energy,
                rankedSummary: ranked,
                narrowPrediction: narrowEnglish >= narrowHindustani ? "english" : "hindustani"))
        }
        return Sweep(modelID: modelID, windowSeconds: windowSeconds, results: results)
    }

    /// The one family occupying at least `labelPurity` of the window, or `nil`.
    ///
    /// Silence between sentences counts toward neither family, so a window
    /// spanning the tail of one sentence, a 350 ms gap and the head of the next
    /// is only labelled when both sentences are the same language.
    private static func truth(forWindow window: ClosedRange<TimeInterval>,
                              spans: [Span]) -> String? {
        var overlap: [String: TimeInterval] = [:]
        for span in spans {
            let low = max(window.lowerBound, span.start)
            let high = min(window.upperBound, span.end)
            guard high > low else { continue }
            overlap[span.family, default: 0] += high - low
        }
        let width = window.upperBound - window.lowerBound
        guard let (family, seconds) = overlap.max(by: { $0.value < $1.value }) else { return nil }
        let others = overlap.values.reduce(0, +) - seconds
        // Any measurable amount of the other family disqualifies the window,
        // regardless of how much silence it also holds.
        guard others < 0.02, seconds >= width * labelPurity else { return nil }
        return family
    }
}
