import AVFoundation
import CoreMedia
import Foundation
import os
import ScribeCore
#if canImport(Speech)
import Speech
#endif

/// Apple's on-device recogniser, doing two jobs at once.
///
/// Job one is live English text, which it produces with genuinely low latency
/// under `.progressiveTranscription` with volatile results switched on.
///
/// Job two *used* to be language detection, and it is now the second opinion on
/// it. Measurement on this machine found English tokens scoring 0.83–0.999 while
/// Hindustani tokens scored 0.042–0.58 through the same `en_US` model, which is a
/// wide enough gap to classify on — but the confidence attribute is attached only
/// to **final** results, and this transcriber finalises roughly every three
/// seconds. That put an irreducible ~2.8 s of processing lag under every language
/// decision. `AcousticLanguageIdentifier` now decides from the audio in about
/// 33 ms, and confidence confirms it after the fact. The reporting options below
/// still request it, because a second independent signal is worth having and it
/// costs nothing.
///
/// What it cannot do, established conclusively, is produce Urdu or Hindi
/// *script*. Every Indic locale on this OS build — `mul_IN`, `hi_IN`, `ur_IN`,
/// `bn_IN`, even `ta_IN`, which is a different language family — returns
/// byte-identical romanized Latin for the same clip. They are aliases for one
/// shared transliterating model. That single finding is why whisper.cpp is in
/// this project at all, and why this engine only ever hosts `en_US`.
@available(macOS 26, iOS 26, *)
public actor AppleSpeechEngine: TranscriptionEngine {

    public nonisolated let identifier: String
    private let log = Logger(subsystem: "com.scribe.app", category: "AppleSpeech")

    private let requestedLocale: Locale
    private let source: AudioSource
    private let reservations: LocaleReservationManager

    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var detector: SpeechDetector?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resolvedLocale: Locale?
    private var analyzerFormat: AVAudioFormat?

    private var resultsContinuation: AsyncStream<TranscriptSegment>.Continuation?
    private var activityContinuation: AsyncStream<SpeechActivity>.Continuation?
    private var collectorTasks: [Task<Void, Never>] = []
    private var isPrepared = false
    private var didFinalize = false
    /// Why a result stream ended, when it ended for a reason.
    ///
    /// A transcriber that stops producing without saying so is the worst
    /// failure this app has: recording continues, the file is fine, and the
    /// transcript simply stops. So the reason is captured for the coordinator
    /// to surface rather than only written to the log.
    private var collectorFailure: String?

    public var lastCollectorFailure: String? { collectorFailure }

    /// A `SpeechDetector` verdict for a stretch of audio. Used to place
    /// utterance boundaries so the router decides per spoken utterance rather
    /// than per fixed window, which is what keeps a decision from landing in
    /// the middle of a word.
    public struct SpeechActivity: Sendable {
        public let range: CMTimeRange
        public let speechDetected: Bool
        public let isFinal: Bool
    }

    public static var isAvailable: Bool {
        if #available(macOS 26, iOS 26, *) { return true }
        return false
    }

    public var supportedLanguages: [Locale] {
        get async {
            let installed = await SpeechTranscriber.installedLocales
            // Only English is claimed. The Indic locales are installed and
            // would happily run, but they produce romanized text, so claiming
            // them here would advertise a capability the engine does not have.
            return installed.filter { $0.identifier.hasPrefix("en") }
        }
    }

    /// The format the analyzer negotiated, so the caller can convert once
    /// rather than guessing. 16 kHz mono Int16 interleaved on this machine.
    public var negotiatedFormat: AVAudioFormat? { analyzerFormat }

    public var localeIdentifier: String? { resolvedLocale?.identifier }

    /// Names, products and jargon to bias recognition towards.
    ///
    /// Safe to pass here in a way it is not to whisper: this is a contextual
    /// string list the recogniser weights, not a decoder prompt that
    /// conditions orthography. The caller still supplies only the terms for
    /// the language this engine was built for, so an Urdu name never reaches
    /// an English recogniser that has no idea what to do with it.
    private let contextualStrings: [String]

    public init(locale: Locale = Locale(identifier: "en_US"),
                source: AudioSource = .mixed,
                contextualStrings: [String] = [],
                reservations: LocaleReservationManager = .shared) {
        self.requestedLocale = locale
        self.source = source
        self.contextualStrings = contextualStrings
        self.reservations = reservations
        self.identifier = "apple.\(locale.identifier)"
    }

    // MARK: Lifecycle

    public func prepare(languages: [Locale]) async throws {
        guard !isPrepared else { return }

        let locale = languages.first ?? requestedLocale
        let resolved = try await reservations.reserve(locale)
        resolvedLocale = resolved

        // `.progressiveTranscription` plus volatile and fast results is the
        // combination that makes English feel live. `.transcriptionConfidence`
        // is no longer the language detector — that is now acoustic and does not
        // wait for finalisation — but it is kept as independent confirmation,
        // which costs nothing and is what flags a segment the two signals
        // disagree about.
        let transcriber = SpeechTranscriber(
            locale: resolved,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        let detector = SpeechDetector(
            detectionOptions: .init(sensitivityLevel: .medium),
            reportResults: true)

        let modules: [any SpeechModule] = [transcriber, detector]
        try await reservations.ensureAssetsInstalled(for: modules)

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            // Measured cause: assets not installed. Everything else returns a
            // real format, so this is worth naming precisely rather than
            // reporting as a generic failure.
            throw TranscriptionError.engineUnavailable(
                "no audio format is compatible with \(resolved.identifier); its speech assets are probably not installed")
        }
        analyzerFormat = format

        let analyzer = SpeechAnalyzer(modules: modules)
        if !contextualStrings.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings = [.general: contextualStrings]
            // A vocabulary that will not attach is not worth failing a
            // transcription over: the recording still transcribes, just
            // without the bias.
            do {
                try await analyzer.setContext(context)
                log.info("biasing recognition towards \(self.contextualStrings.count) custom term(s)")
            } catch {
                log.error("could not apply custom vocabulary: \(error.localizedDescription, privacy: .public)")
            }
        }
        try await analyzer.prepareToAnalyze(in: format)

        let (inputStream, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.inputContinuation = inputContinuation
        try await analyzer.start(inputSequence: inputStream)

        self.analyzer = analyzer
        self.transcriber = transcriber
        self.detector = detector
        startCollectors(transcriber: transcriber, detector: detector)
        isPrepared = true
        log.info("prepared with \(resolved.identifier) at \(Int(format.sampleRate)) Hz")
    }

    private func startCollectors(transcriber: SpeechTranscriber, detector: SpeechDetector) {
        let transcriptionTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    await self?.handle(result)
                }
            } catch {
                await self?.noteCollectorFailure(error, stream: "transcriber")
            }
            await self?.closeResultsIfFinished()
        }
        let detectionTask = Task { [weak self] in
            do {
                for try await result in detector.results {
                    await self?.handle(activity: result)
                }
            } catch {
                await self?.noteCollectorFailure(error, stream: "detector")
            }
        }
        collectorTasks = [transcriptionTask, detectionTask]
    }

    private func noteCollectorFailure(_ error: any Error, stream: String) {
        let description = "\(stream) stream failed: \(error.localizedDescription)"
        collectorFailure = description
        log.error("\(description, privacy: .public)")
    }

    private func closeResultsIfFinished() {
        resultsContinuation?.finish()
        activityContinuation?.finish()
    }

    // MARK: Results

    private func handle(_ result: SpeechTranscriber.Result) {
        let attributed = result.text
        let plain = String(attributed.characters)
        guard !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let start = CMTimeGetSeconds(result.range.start)
        let end = CMTimeGetSeconds(result.range.end)

        guard result.isFinal else {
            // Volatile results are for the user to read, not for the router to
            // reason about: the confidence attribute is often not attached yet,
            // and a missing confidence read as a number would be a fabricated
            // language signal.
            let (mean, _) = Self.meanConfidence(of: attributed)
            resultsContinuation?.yield(TranscriptSegment(
                text: plain,
                startMediaTime: start.isFinite ? start : 0,
                endMediaTime: end.isFinite ? end : start,
                localeIdentifier: resolvedLocale?.identifier,
                confidence: mean,
                source: source,
                isFinal: false,
                engineIdentifier: identifier))
            return
        }

        // A single final result routinely spans several sentences — one
        // observed result covered 8.6 s and two whole Urdu sentences. Routing
        // at that granularity makes a language switch cost as much speech as
        // the longest result happens to be, which is what pushed measured
        // switch latency to 13 s. Splitting on the per-run audio time ranges
        // recovers phrase-level decisions from data the transcriber already
        // provides.
        let phrases = Self.splitIntoPhrases(attributed,
                                            resultStart: start.isFinite ? start : 0,
                                            resultEnd: end.isFinite ? end : start)
        for phrase in phrases {
            resultsContinuation?.yield(TranscriptSegment(
                text: phrase.text,
                startMediaTime: phrase.start,
                endMediaTime: phrase.end,
                localeIdentifier: resolvedLocale?.identifier,
                confidence: phrase.confidence,
                source: source,
                isFinal: true,
                engineIdentifier: identifier))
        }
    }

    struct Phrase {
        let text: String
        let start: TimeInterval
        let end: TimeInterval
        let confidence: Double?
        let tokenCount: Int
    }

    /// Longest a phrase may run before being cut regardless of punctuation.
    ///
    /// This used to be the main lever on switch latency, back when a switch cost
    /// two finalised phrases. It is not any more — the language decision no longer
    /// waits for this stream at all — but the value still matters for a different
    /// reason, and 0.9 s is still right for it.
    ///
    /// What it now controls is the granularity at which text can be *tagged*. Each
    /// phrase is labelled from the language-ID windows overlapping its own time
    /// range, so a phrase is the smallest unit that can carry its own script. Long
    /// phrases straddle a language change and have to be assigned wholesale to one
    /// side of it. Below 0.9 s phrases start carrying too few tokens for the
    /// register lexicon to find a marker word in, which is a different signal and
    /// still needs text.
    private static let maximumPhraseDuration: TimeInterval = 0.9
    /// A gap this long between runs reads as a phrase boundary.
    private static let phraseGapThreshold: TimeInterval = 0.32

    /// Groups a result's attributed runs into phrases at sentence endings and
    /// pauses.
    ///
    /// Falls back to returning the whole result as one phrase when the runs
    /// carry no time ranges, which is the correct degradation: coarse routing
    /// is worse than fine routing but far better than none.
    static func splitIntoPhrases(_ text: AttributedString,
                                 resultStart: TimeInterval,
                                 resultEnd: TimeInterval) -> [Phrase] {
        struct Run {
            let text: String
            let start: TimeInterval
            let end: TimeInterval
            let confidence: Double?
        }
        var runs: [Run] = []
        for run in text.runs {
            let fragment = String(text[run.range].characters)
            guard !fragment.isEmpty else { continue }
            let confidence = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self]
            guard let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self] else {
                continue
            }
            let start = CMTimeGetSeconds(range.start)
            let end = CMTimeGetSeconds(range.end)
            guard start.isFinite, end.isFinite else { continue }
            runs.append(Run(text: fragment, start: start, end: max(end, start), confidence: confidence))
        }

        guard !runs.isEmpty else {
            let (mean, count) = meanConfidence(of: text)
            let plain = String(text.characters)
            return [Phrase(text: plain.trimmingCharacters(in: .whitespaces),
                           start: resultStart,
                           end: resultEnd,
                           confidence: mean,
                           tokenCount: max(count, plain.split(whereSeparator: \.isWhitespace).count))]
        }
        runs.sort { $0.start < $1.start }

        var phrases: [Phrase] = []
        var current: [Run] = []

        func flush() {
            guard !current.isEmpty else { return }
            let joined = current.map(\.text).joined()
            let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { current = [] }
            guard !trimmed.isEmpty else { return }
            // Character-weighted, matching `meanConfidence`: an unweighted mean
            // would let a one-character run of noise outvote a whole word.
            var weightedSum = 0.0
            var weight = 0.0
            for run in current {
                guard let confidence = run.confidence else { continue }
                let characters = Double(max(1, run.text.count))
                weightedSum += confidence * characters
                weight += characters
            }
            phrases.append(Phrase(
                text: trimmed,
                start: current.first!.start,
                end: current.last!.end,
                confidence: weight > 0 ? weightedSum / weight : nil,
                tokenCount: trimmed.split(whereSeparator: \.isWhitespace).count))
        }

        for (index, run) in runs.enumerated() {
            current.append(run)
            let endsSentence = run.text.trimmingCharacters(in: .whitespaces).last
                .map { ".?!\u{06D4}\u{0964}…".contains($0) } ?? false
            let gapFollows = index + 1 < runs.count
                && runs[index + 1].start - run.end >= phraseGapThreshold
            let tooLong = run.end - current[0].start >= maximumPhraseDuration
            if endsSentence || gapFollows || tooLong { flush() }
        }
        flush()
        return phrases
    }

    private func handle(activity result: SpeechDetector.Result) {
        activityContinuation?.yield(SpeechActivity(range: result.range,
                                                   speechDetected: result.speechDetected,
                                                   isFinal: result.isFinal))
    }

    /// Mean of the per-run `transcriptionConfidence` values, weighted by how
    /// many characters each run covers.
    ///
    /// Character weighting rather than a flat mean over runs: the runs are not
    /// equal-sized, and an unweighted mean lets a one-character run of noise
    /// count as much as a whole confidently-recognised word. Returns `nil`
    /// when no run carried a confidence, which happens for volatile results
    /// before the attribute has been attached.
    static func meanConfidence(of text: AttributedString) -> (Double?, Int) {
        var weightedSum = 0.0
        var weight = 0.0
        var runCount = 0
        for run in text.runs {
            guard let confidence = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self] else {
                continue
            }
            let characters = max(1, text[run.range].characters.count)
            weightedSum += confidence * Double(characters)
            weight += Double(characters)
            runCount += 1
        }
        guard weight > 0 else { return (nil, 0) }
        return (weightedSum / weight, runCount)
    }

    public func results() -> AsyncStream<TranscriptSegment> {
        if let existing = resultsContinuation {
            // Replacing a live continuation would silently orphan the previous
            // consumer, so the second caller gets an immediately-finished
            // stream instead of half the results.
            log.error("results() called twice; the second stream will be empty")
            _ = existing
            let (stream, continuation) = AsyncStream<TranscriptSegment>.makeStream()
            continuation.finish()
            return stream
        }
        let (stream, continuation) = AsyncStream<TranscriptSegment>.makeStream()
        resultsContinuation = continuation
        return stream
    }

    /// Utterance boundaries from `SpeechDetector`, running as a fourth module
    /// on the same analyzer.
    public func speechActivity() -> AsyncStream<SpeechActivity> {
        let (stream, continuation) = AsyncStream<SpeechActivity>.makeStream()
        activityContinuation = continuation
        return stream
    }

    // MARK: Audio in

    public func consume(_ buffer: AVAudioPCMBuffer, at time: CMTime) async {
        guard isPrepared, !didFinalize else { return }
        inputContinuation?.yield(AnalyzerInput(buffer: buffer, bufferStartTime: time))
    }

    public func finalize() async throws {
        guard isPrepared, !didFinalize else { return }
        didFinalize = true
        inputContinuation?.finish()
        inputContinuation = nil
        try await analyzer?.finalizeAndFinishThroughEndOfInput()
        // The collectors drain whatever finalisation flushed before the
        // streams close, so waiting on them is what makes the last utterance
        // of a meeting actually appear.
        for task in collectorTasks { _ = await task.value }
        collectorTasks = []
        resultsContinuation?.finish()
        activityContinuation?.finish()
    }

    public func teardown() async {
        inputContinuation?.finish()
        inputContinuation = nil
        for task in collectorTasks { task.cancel() }
        collectorTasks = []
        if let analyzer, !didFinalize {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        analyzer = nil
        transcriber = nil
        detector = nil
        resultsContinuation?.finish()
        resultsContinuation = nil
        activityContinuation?.finish()
        activityContinuation = nil
        if let resolvedLocale {
            await reservations.release(resolvedLocale)
        }
        resolvedLocale = nil
        isPrepared = false
        didFinalize = false
    }
}
