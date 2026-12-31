import Foundation
import os
import ScribeCore
import whisper

/// Decides English versus Hindustani from raw audio, independently of any
/// transcription.
///
/// This exists because of a hard limit in the Speech framework. Apple's
/// per-token `transcriptionConfidence` separates the two languages very well
/// (English 0.83–0.999, Hindustani 0.042–0.58) but the attribute is attached
/// **only to final results**; every volatile result on this OS build carries a
/// nil confidence. The transcriber finalises roughly every three seconds, so
/// confidence-based routing had a floor of about 2.8 s of processing lag no
/// amount of tuning could lower. Measured end-to-end switch latency was 4.8 s.
///
/// Whisper's own language identification has no such dependency: it needs the
/// encoder plus a **single** decoder step on the special start-of-transcript
/// token, whose logits over the 99 language tokens are the answer. On a `tiny`
/// model that is 33 ms, and it runs on whatever audio is handed to it the moment
/// it arrives.
///
/// The risk in this approach was never the cost, it was the window. Whisper's mel
/// frontend is built around a fixed 30 s window and pads anything shorter with
/// silence, so a 1.5 s window is 1.5 s of speech and 28.5 s of nothing — the same
/// thing the reference implementation does for short clips, but no guarantee the
/// posterior survives it. It does, and the shape of how it survives is what set
/// every constant here: measured on the code-switched clip, English windows are
/// classified correctly 193 times out of 193 at every length from 0.75 s up,
/// while Hindustani needs length — 82.3% at 0.75 s, 94.9% at 1.0 s, 99.0% at
/// 1.5 s, 100% at 2.0 s.
///
/// Two constraints on the caller, both of which the coordinator honours:
///
/// * **This is not the Urdu-versus-Hindi decision.** That distinction is
///   lexical, not acoustic — they are the same spoken language — and an
///   earlier investigation established that whisper's decode confidence
///   favours Hindi on every clip including genuinely Urdu ones, reflecting
///   training-data imbalance. The register question stays with
///   `RegisterLexicon` scoring whisper's native-script output. Accordingly
///   `hi` and `ur` are summed here and never compared against each other.
/// * **Silence must be filtered out before calling.** With no speech in the
///   window the language posterior is meaningless but still confident-looking;
///   `speechEnergy` is provided so the caller can gate on it cheaply.
public actor AcousticLanguageIdentifier {

    /// One window's worth of acoustic language evidence.
    public struct Verdict: Sendable, Equatable {
        public let windowStartMediaTime: TimeInterval
        public let windowEndMediaTime: TimeInterval
        /// Probability of English against Hindustani, renormalised over just
        /// those two families so it is a genuine two-way posterior rather than
        /// a share of all 99 languages.
        public let englishProbability: Double
        /// How much of the 99-language posterior landed on either family. Low
        /// values mean the model was not confident it heard *either*, which is
        /// what silence, music and cross-talk look like, so it is a usable
        /// abstain signal rather than a diagnostic.
        public let familyMass: Double
        /// English's own share of the full 99-language posterior.
        ///
        /// Reported separately from `englishProbability` because the two answer
        /// different questions and only this one catches the model's worst
        /// habit. Asked about a pure tone, `tiny` returns `en=0.38 ko=0.21
        /// zh=0.07 ja=0.06`: renormalised over the two families that is a
        /// 0.94 vote for English, confident-looking and wrong. English is
        /// whisper's fallback answer for audio it cannot place, so the absolute
        /// figure is what distinguishes "heard English" — measured at 0.93 and
        /// above on every English window of the calibration clip — from "heard
        /// something and shrugged".
        public let englishMass: Double
        /// The same for Hindi, Urdu and their neighbours summed.
        public let hindustaniMass: Double
        /// Whisper's own top pick over all 99 languages, for the log.
        public let topLanguageCode: String
        public let topLanguageProbability: Double
        public let inferenceSeconds: Double

        public var duration: TimeInterval { max(0, windowEndMediaTime - windowStartMediaTime) }
    }

    /// Everything the model returned, used by the calibration harness and not
    /// on the live path.
    public struct DetailedVerdict: Sendable {
        public let verdict: Verdict
        /// Codes and probabilities, highest first.
        public let ranked: [(code: String, probability: Double)]
        public let melSeconds: Double
    }

    private let log = Logger(subsystem: "com.scribe.app", category: "LanguageID")
    private let model: LanguageIDModel
    private let modelURL: URL
    private var context: WhisperContextBox?

    /// Its own serial queue, and deliberately not the transcription engine's.
    ///
    /// A language decision that had to wait behind a 1.6 s `whisper_full` call
    /// would have given back the entire latency this class exists to remove.
    /// Two whisper contexts on one Metal device do contend, and the cost of that
    /// is visible but small: 33 ms per window with the GPU otherwise idle, 55 ms
    /// averaged over a full code-switched run with the large model transcribing
    /// alongside.
    private let queue = DispatchQueue(label: "com.scribe.languageid.inference",
                                      qos: .userInitiated)

    public private(set) var inferenceCount = 0
    public private(set) var totalInferenceSeconds: Double = 0
    public private(set) var lastInferenceSeconds: Double = 0

    public var meanInferenceSeconds: Double {
        inferenceCount > 0 ? totalInferenceSeconds / Double(inferenceCount) : 0
    }

    public init(model: LanguageIDModel, modelURL: URL) {
        self.model = model
        self.modelURL = modelURL
    }

    public var isLoaded: Bool { context != nil }

    public func prepare() async throws {
        guard context == nil else { return }
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw TranscriptionError.modelMissing(model.displayName)
        }
        WhisperEngine.installLogSuppressionOnce()
        let path = modelURL.path
        let logger = log
        context = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard InferenceActivity.shared.begin() else {
                    continuation.resume(throwing: InferenceActivity.InferenceSealed())
                    return
                }
                defer { InferenceActivity.shared.end() }
                var params = whisper_context_default_params()
                params.use_gpu = true
                params.flash_attn = true
                guard let pointer = whisper_init_from_file_with_params(path, params) else {
                    continuation.resume(throwing: TranscriptionError.modelMissing(path))
                    return
                }
                guard whisper_is_multilingual(pointer) != 0 else {
                    // An English-only build has no language tokens at all, so
                    // the detector would return `en` for Urdu rather than fail.
                    whisper_free(pointer)
                    continuation.resume(throwing: TranscriptionError.engineUnavailable(
                        "\(path) is an English-only model and cannot identify languages"))
                    return
                }
                logger.info("language-ID model loaded: \(path, privacy: .public)")
                continuation.resume(returning: WhisperContextBox(pointer: pointer))
            }
        }
    }

    public func teardown() async {
        guard let context else { return }
        self.context = nil
        await withCheckedContinuation { continuation in
            queue.async {
                // Skipped once the process has sealed: the context is about to
                // stop existing along with the address space, and freeing it
                // against a Metal device that is already being torn down is the
                // crash rather than the cure.
                if InferenceActivity.shared.begin() {
                    whisper_free(context.pointer)
                    InferenceActivity.shared.end()
                }
                continuation.resume()
            }
        }
    }

    // MARK: Identification

    /// Runs the encoder and one decoder step over `samples`.
    ///
    /// `samples` must be 16 kHz mono. Anything shorter than 30 s is zero-padded
    /// to the encoder's fixed window by whisper.cpp itself, which is exactly
    /// what the reference implementation does for short clips, so a 1.5 s
    /// window is a supported input rather than an abuse of the API.
    public func identify(samples: [Float],
                         startMediaTime: TimeInterval) async throws -> Verdict {
        try await detailedIdentify(samples: samples, startMediaTime: startMediaTime).verdict
    }

    public func detailedIdentify(samples: [Float],
                                 startMediaTime: TimeInterval) async throws -> DetailedVerdict {
        guard let context else { throw TranscriptionError.modelMissing(model.displayName) }
        guard samples.count >= Int(TranscriptionAudioFormat.sampleRate * 0.2) else {
            throw TranscriptionError.engineUnavailable("a language-ID window needs at least 0.2 s of audio")
        }
        let threads = Self.threadCount
        let outcome: (probabilities: [Float], top: Int32, mel: Double, detect: Double) =
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    do {
                        continuation.resume(returning:
                            try Self.runDetection(context: context, samples: samples, threads: threads))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }

        let elapsed = outcome.mel + outcome.detect
        inferenceCount += 1
        lastInferenceSeconds = elapsed
        totalInferenceSeconds += elapsed

        let ranked = Self.rank(outcome.probabilities)
        let english = Self.mass(of: outcome.probabilities, over: Self.englishCodes)
        let hindustani = Self.mass(of: outcome.probabilities, over: Self.hindustaniCodes)
        let familyMass = english + hindustani
        let verdict = Verdict(
            windowStartMediaTime: startMediaTime,
            windowEndMediaTime: startMediaTime
                + Double(samples.count) / TranscriptionAudioFormat.sampleRate,
            // An even split when neither family registered at all, so an
            // abstain reads as "no evidence" instead of as evidence for
            // whichever family happened to round higher.
            englishProbability: familyMass > 0 ? english / familyMass : 0.5,
            familyMass: familyMass,
            englishMass: english,
            hindustaniMass: hindustani,
            topLanguageCode: ranked.first?.code ?? "?",
            topLanguageProbability: ranked.first?.probability ?? 0,
            inferenceSeconds: elapsed)
        return DetailedVerdict(verdict: verdict, ranked: ranked, melSeconds: outcome.mel)
    }

    /// Root-mean-square level of a window, for the caller's silence gate.
    ///
    /// Deliberately here rather than in the caller so the threshold and the
    /// measurement stay together, and deliberately RMS rather than a real VAD:
    /// this only has to distinguish "someone is talking" from "nothing is
    /// happening", and it has to cost nothing on the audio path.
    public static func speechEnergy(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sum = 0.0
        for sample in samples { sum += Double(sample) * Double(sample) }
        return (sum / Double(samples.count)).squareRoot()
    }

    /// Below this RMS a window is treated as silence and not sent to the model.
    ///
    /// Measured on the code-switched clip: speech frames run 0.094–0.281 and the
    /// inter-sentence gaps are digital silence, so this sits about twenty-three
    /// times below the quietest speech and the exact value does not matter on
    /// that material.
    ///
    /// The limitation is worth stating, because the test audio is synthesised and
    /// its silence is exactly zero. A real room's noise floor could sit above
    /// this, in which case the envelope would read as continuously voiced. That
    /// degrades rather than breaks: window clipping falls back to a plain rolling
    /// window, and the challenger's voiced requirement falls back to wall-clock
    /// time — which still rejects a word shorter than 1.05 s, just less
    /// precisely. Erring low is the safe direction, because a threshold set too
    /// *high* would read quiet speech as a pause, restart the window at every
    /// syllable and delay every decision by a full second.
    public static let silenceEnergyThreshold: Double = 0.004

    private static var threadCount: Int32 {
        // The encoder is the work here and it runs on the GPU, so this only
        // covers the mel filterbank and the single decoder step. Two threads
        // is enough for those and leaves the pool to the Apple engine, which
        // is what keeps live English feeling live.
        Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 4)))
    }

    static func runDetection(context: WhisperContextBox,
                                     samples: [Float],
                                     threads: Int32) throws
        -> (probabilities: [Float], top: Int32, mel: Double, detect: Double) {
        // Registered for the whole of both calls, so a process on its way out
        // knows a graph is being built on the GPU and does not free the Metal
        // device underneath it. Without this, quitting mid-window segfaults
        // inside ggml's scheduler.
        try InferenceActivity.shared.withRegistration {
            try runDetectionUnguarded(context: context, samples: samples, threads: threads)
        }
    }

    private static func runDetectionUnguarded(context: WhisperContextBox,
                                              samples: [Float],
                                              threads: Int32) throws
        -> (probabilities: [Float], top: Int32, mel: Double, detect: Double) {
        let melStart = Date()
        let melStatus = samples.withUnsafeBufferPointer { buffer in
            whisper_pcm_to_mel(context.pointer, buffer.baseAddress, Int32(buffer.count), threads)
        }
        let melSeconds = Date().timeIntervalSince(melStart)
        guard melStatus == 0 else { throw TranscriptionError.inferenceFailed(melStatus) }

        let slots = Int(whisper_lang_max_id()) + 1
        var probabilities = [Float](repeating: 0, count: slots)
        let detectStart = Date()
        let top = probabilities.withUnsafeMutableBufferPointer { buffer in
            whisper_lang_auto_detect(context.pointer, 0, threads, buffer.baseAddress)
        }
        let detectSeconds = Date().timeIntervalSince(detectStart)
        guard top >= 0 else { throw TranscriptionError.inferenceFailed(top) }
        return (probabilities, top, melSeconds, detectSeconds)
    }

    // MARK: Language groupings

    /// Whisper codes counted as English.
    static let englishCodes = ["en"]

    /// Whisper codes counted as Hindustani.
    ///
    /// `hi` and `ur` are the language itself. The rest are its immediate
    /// neighbours, all South Asian languages sharing Hindustani's phonology and
    /// none of them remotely confusable with English — so including them cannot
    /// cost English accuracy, and measurement confirms it does not.
    ///
    /// What it buys is smaller than it looks and matters more than it looks. The
    /// ablation in `--lid-bench` scores both groupings from the same runs: at a
    /// 1.5 s window they are identical, 102 of 103 labelled windows either way.
    /// At 1.0 s the neighbours are worth three windows, 111 against 108 of 117 —
    /// and 1.0 s is exactly the length of the *first* window of every utterance,
    /// which is the one that decides how fast a switch is detected. On the
    /// windows where it changed the answer the model had put its mass on `bn`,
    /// `ta` or `mr` with `hi` a close second.
    ///
    /// Which of them wins is never used for anything. The Urdu-versus-Hindi
    /// decision is lexical and happens in `RegisterLexicon`.
    static let hindustaniCodes = ["hi", "ur", "pa", "ne", "mr", "bn", "sa", "gu", "sd"]

    private static let identifierForCode: [String: Int32] = {
        var map: [String: Int32] = [:]
        for code in englishCodes + hindustaniCodes {
            let id = whisper_lang_id(code)
            if id >= 0 { map[code] = id }
        }
        return map
    }()

    static func mass(of probabilities: [Float], over codes: [String]) -> Double {
        codes.reduce(0.0) { total, code in
            guard let id = identifierForCode[code], Int(id) < probabilities.count else { return total }
            return total + Double(probabilities[Int(id)])
        }
    }

    private static func rank(_ probabilities: [Float]) -> [(code: String, probability: Double)] {
        probabilities.enumerated()
            .compactMap { index, probability -> (code: String, probability: Double)? in
                guard probability > 0.0005, let raw = whisper_lang_str(Int32(index)) else { return nil }
                return (String(cString: raw), Double(probability))
            }
            .sorted { $0.probability > $1.probability }
    }
}

/// A model used only for language identification.
///
/// Separate from `WhisperModel` on purpose. `WhisperModel.all` is what decides
/// whether native-script transcription is possible at all, and adding a 75 MB
/// `tiny` to it would make `WhisperEngine.isAvailable` true — and
/// `resolvedModel(preferring:)` return `tiny` — for a user who had only ever
/// downloaded the language-ID model. Their Urdu would come back as garbage
/// while the app claimed to be working.
public struct LanguageIDModel: Sendable, Identifiable, Hashable, Codable, DownloadableWeights {
    public let id: String
    public let fileName: String
    public let displayName: String
    public let byteCount: Int64
    public let sha256: String
    public let url: URL

    public init(id: String,
                fileName: String,
                displayName: String,
                byteCount: Int64,
                sha256: String,
                url: URL) {
        self.id = id
        self.fileName = fileName
        self.displayName = displayName
        self.byteCount = byteCount
        self.sha256 = sha256
        self.url = url
    }

    /// The default, chosen on measurement rather than on size.
    ///
    /// `tiny`, `base` and the 574 MB `large-v3-turbo` already on disk were all
    /// calibrated against the code-switched clip at window lengths from 0.75 s to
    /// 3 s. At the 1.5 s window that ships, `tiny` and `base` are *identically*
    /// accurate — 36 of 36 English windows and 66 of 67 Hindustani windows each —
    /// while `tiny` runs at 42 ms against `base`'s 109 ms. Accuracy climbs with
    /// window length for both, from 94.9% at 1.0 s to 100% at 2.0 s, and the
    /// larger model does not shift that curve.
    ///
    /// So there was nothing to buy. `tiny` is not a compromise here, it is the
    /// measurement.
    public static let tiny = LanguageIDModel(
        id: "lid-tiny",
        fileName: "ggml-tiny.bin",
        displayName: "Whisper Tiny (language ID)",
        byteCount: 77_691_713,
        sha256: "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21",
        url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin")!)

    /// Selectable for material `tiny` cannot separate, which this test set does
    /// not contain. 1.9× the disk and 2.6× the inference time for an identical
    /// score at the shipping window length, so it is not the default.
    ///
    /// Reusing the 574 MB transcription model for this was measured too, since it
    /// is the option that adds no download at all, and it is not viable: 2203 ms
    /// per window against `tiny`'s 42 ms, sixty times the cost for the same
    /// answer. Language ID needs the encoder plus one decoder step, and on a
    /// 32-layer 1280-dimension encoder that is still most of a transcription.
    public static let base = LanguageIDModel(
        id: "lid-base",
        fileName: "ggml-base.bin",
        displayName: "Whisper Base (language ID)",
        byteCount: 147_951_465,
        sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe",
        url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin")!)

    public static let all: [LanguageIDModel] = [tiny, base]

    public static func model(id: String) -> LanguageIDModel? {
        all.first { $0.id == id }
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}
