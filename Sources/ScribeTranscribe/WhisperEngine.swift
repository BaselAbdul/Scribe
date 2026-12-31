import AVFoundation
import CoreMedia
import Foundation
import os
import ScribeCore
import whisper
#if os(iOS)
import UIKit
#endif

/// whisper.cpp, and the only thing on this machine that can write Urdu in
/// Nastaliq or Hindi in Devanagari.
///
/// Two behaviours of the underlying library shape this whole file.
///
/// **The language parameter chooses the script.** Passing `"ur"` produces
/// Perso-Arabic, `"hi"` produces Devanagari, and the same audio yields either
/// one on demand. That is the capability Apple's recogniser lacks entirely.
///
/// **`language = "auto"` latches.** It decides once from the first 30-second
/// window and then writes the whole file in that script. Measured on the
/// English→Urdu→English→Hindi test clip, `"auto"` picked Hindi and rendered
/// the Urdu-register passage in Devanagari — correct words, wrong script, and
/// exactly the failure the router exists to prevent. So the language is always
/// passed explicitly, per utterance, and `"auto"` is never used for routed
/// audio.
public actor WhisperEngine: TranscriptionEngine {

    public nonisolated let identifier: String
    private let log = Logger(subsystem: "com.scribe.app", category: "Whisper")

    private let model: WhisperModel
    private let modelURL: URL
    private let source: AudioSource
    private var context: WhisperContextBox?

    /// Serial queue that every `whisper_*` call runs on.
    ///
    /// Not just actor isolation: `whisper_full` blocks for around a second,
    /// and blocking a cooperative-pool thread for that long starves unrelated
    /// async work in the app — including the Apple engine's result collector,
    /// which is what keeps English feeling live. A dedicated thread keeps the
    /// two engines genuinely concurrent.
    private let queue = DispatchQueue(label: "com.scribe.whisper.inference",
                                      qos: .userInitiated)

    private var resultsContinuation: AsyncStream<TranscriptSegment>.Continuation?
    /// Streaming mode buffers audio and transcribes it in one pass at
    /// `finalize()`. Live routing does not use this path — it calls
    /// `transcribe(_:language:)` per utterance instead.
    private var streamingBuffer: [Float] = []
    private var streamingStartTime: TimeInterval?
    private var isCancelled = false

    /// Wall-clock seconds of the last inference, for the UI and for
    /// verification. Kept per-engine rather than global because the two
    /// engines' costs are not comparable.
    public private(set) var lastInferenceSeconds: Double = 0
    public private(set) var totalInferenceSeconds: Double = 0
    public private(set) var inferenceCount: Int = 0

    public static var isAvailable: Bool {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Scribe/Models", isDirectory: true)
        return WhisperModel.all.contains { model in
            let url = base.appendingPathComponent(model.fileName)
            guard let size = try? FileManager.default
                .attributesOfItem(atPath: url.path)[.size] as? Int64 else { return false }
            return size == model.byteCount
        }
    }

    public var supportedLanguages: [Locale] {
        get async {
            // whisper.cpp supports 99 languages; these are the ones Scribe
            // routes to, and claiming the rest would be advertising untested
            // behaviour.
            [Locale(identifier: "en_US"),
             Locale(identifier: "ur_PK"),
             Locale(identifier: "hi_IN")]
        }
    }

    public init(model: WhisperModel = .largeV3TurboQ5,
                modelURL: URL,
                source: AudioSource = .mixed) {
        self.model = model
        self.modelURL = modelURL
        self.source = source
        self.identifier = "whisper.\(model.id)"
    }

    /// Convenience that resolves the model from the store, throwing a message
    /// naming the missing download rather than a path.
    public static func make(preferringModelID id: String? = nil,
                            source: AudioSource = .mixed,
                            store: WhisperModelStore = .shared) async throws -> WhisperEngine {
        guard let model = await store.resolvedModel(preferring: id),
              let url = await store.installedURL(for: model) else {
            let wanted = id.flatMap(WhisperModel.model(id:)) ?? .largeV3TurboQ5
            throw TranscriptionError.modelMissing(wanted.displayName)
        }
        return WhisperEngine(model: model, modelURL: url, source: source)
    }

    // MARK: Lifecycle

    /// Whether a context may be created with Metal enabled.
    ///
    /// On macOS, always. On iOS, only while the app is frontmost: the system
    /// refuses command-buffer submission from a backgrounded app and kills the
    /// process for trying. A context built here is built once and keeps
    /// whatever backend it was given, so this has to be asked at creation
    /// time — which is also why `TranscriptionCoordinator` frees the context
    /// on backgrounding rather than letting a GPU-backed one survive into a
    /// state where every inference through it would fail.
    ///
    /// A CPU context is not a failure, it is the slow path: correct output,
    /// roughly an order of magnitude longer.
    @MainActor public static var isGPUPermitted: Bool {
        #if targetEnvironment(simulator)
        // The iOS Simulator's Metal is a translation layer onto the Mac's GPU,
        // and it cannot run ggml's kernels. The failure is not a clean error:
        // the shader library compiles — the only diagnostics are four
        // unused-variable warnings — and the process is then killed during
        // context creation, so it reads as a crash in whatever ran next.
        //
        // Worth stating that this is not caution. Leaving it on crashed the
        // test bundle three times in a row, and would crash the app for anyone
        // who ran it in a simulator, which is everyone before the first device
        // build.
        //
        // The CPU path is not a degraded mode, it is the slow one: identical
        // output, roughly an order of magnitude longer. Metal on a physical
        // device is a separate question that a simulator cannot answer either
        // way.
        false
        #elseif os(iOS)
        UIApplication.shared.applicationState == .active
        #else
        true
        #endif
    }

    public func prepare(languages: [Locale]) async throws {
        guard context == nil else { return }
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw TranscriptionError.modelMissing(model.displayName)
        }
        Self.installLogSuppressionOnce()

        let path = modelURL.path
        let logger = log
        let useGPU = await Self.isGPUPermitted
        let box: WhisperContextBox = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard InferenceActivity.shared.begin() else {
                    continuation.resume(throwing: InferenceActivity.InferenceSealed())
                    return
                }
                defer { InferenceActivity.shared.end() }
                var params = whisper_context_default_params()
                // Metal on this M4 loads the shaders straight out of the
                // framework's embedded __ggml_metallib section, so GPU
                // inference needs nothing shipped alongside the binary. The
                // iOS slices of the same XCFramework carry the same section.
                params.use_gpu = useGPU
                params.flash_attn = useGPU
                guard let pointer = whisper_init_from_file_with_params(path, params) else {
                    continuation.resume(throwing: TranscriptionError.modelMissing(path))
                    return
                }
                logger.info("loaded \(path, privacy: .public) (gpu: \(useGPU))")
                continuation.resume(returning: WhisperContextBox(pointer: pointer))
            }
        }
        context = box
    }

    /// Transcribes one utterance in a language the router has already chosen.
    ///
    /// This is the live path, and the one that matters. The returned segments
    /// carry `language` as given rather than as guessed, because the guess is
    /// what the router just spent its evidence on.
    /// One inference's output together with how long the inference itself
    /// took.
    ///
    /// The duration is returned rather than read back from a property because
    /// `lastInferenceSeconds` is shared mutable state on the actor: with
    /// several corrections in flight, each caller would read whichever value
    /// landed most recently rather than its own. That mistake made the
    /// reported mean 14.9 s against a true 0.8 s.
    public struct Transcription: Sendable {
        public let segments: [TranscriptSegment]
        /// Time spent inside `whisper_full`, excluding time queued behind
        /// another inference. Queue wait is real latency but it is not model
        /// cost, and conflating them makes the model look an order of
        /// magnitude slower than it is.
        public let inferenceSeconds: Double
        public let queueWaitSeconds: Double
    }

    /// - Parameter useFullEncoderContext: forces the full 30-second encoder
    ///   window instead of one scaled to the utterance. Costs roughly 0.7 s
    ///   more but is measurably more accurate on hard audio, which matters
    ///   when the result is being used to *decide* something rather than just
    ///   to display. The confirmatory Urdu-versus-Hindi decode is exactly that
    ///   case: at the scaled context it dropped the one Sanskritic marker word
    ///   in the sentence, and the register call silently fell back to the
    ///   default.
    public func transcribe(_ utterance: Utterance,
                           language: TranscriptLanguage,
                           priorContext: String? = nil,
                           useFullEncoderContext: Bool = false) async throws -> Transcription {
        guard let context else { throw TranscriptionError.modelMissing(model.displayName) }
        guard !utterance.samples.isEmpty else {
            return Transcription(segments: [], inferenceSeconds: 0, queueWaitSeconds: 0)
        }
        isCancelled = false

        let samples = utterance.samples
        let code = language.whisperCode
        let audioContext = useFullEncoderContext
            ? 0
            : Self.audioContextSize(forDuration: utterance.duration)
        let prompt = priorContext
        let identifier = self.identifier
        let localeIdentifier = language.localeIdentifier
        let source = utterance.source
        let start = utterance.startMediaTime
        let cancellationFlag = CancellationFlag()
        self.activeCancellation = cancellationFlag

        let enqueuedAt = Date()
        let outcome: (raw: [RawSegment], inference: Double, wait: Double) =
            try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let begunAt = Date()
                let wait = begunAt.timeIntervalSince(enqueuedAt)
                do {
                    let segments = try Self.runInference(context: context,
                                                         samples: samples,
                                                         languageCode: code,
                                                         audioContext: audioContext,
                                                         prompt: prompt,
                                                         cancellation: cancellationFlag)
                    continuation.resume(returning: (segments,
                                                    Date().timeIntervalSince(begunAt),
                                                    wait))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        let raw = outcome.raw
        lastInferenceSeconds = outcome.inference
        totalInferenceSeconds += outcome.inference
        inferenceCount += 1
        activeCancellation = nil

        // whisper's own timestamps become unreliable once `audio_ctx` is
        // shrunk below roughly half — a 6.1 s clip came back claiming 21.8 s.
        // The utterance's own boundaries are known independently and exactly,
        // so they win whenever the model's numbers do not fit inside them.
        let totalDuration = utterance.duration
        let segments = raw.enumerated().map { index, segment in
            var segmentStart = start + segment.start
            var segmentEnd = start + segment.end
            if segment.end > totalDuration * 1.25 || segment.end <= segment.start {
                let share = totalDuration / Double(max(1, raw.count))
                segmentStart = start + share * Double(index)
                segmentEnd = segmentStart + share
            }
            return TranscriptSegment(
                text: segment.text,
                startMediaTime: segmentStart,
                endMediaTime: min(segmentEnd, start + totalDuration),
                localeIdentifier: localeIdentifier,
                confidence: segment.confidence,
                source: source,
                isFinal: true,
                engineIdentifier: identifier)
        }
        return Transcription(segments: segments,
                             inferenceSeconds: outcome.inference,
                             queueWaitSeconds: outcome.wait)
    }

    /// How much this model believes it is hearing English, and how much Urdu or Hindi.
    ///
    /// The large model has a far better ear for this than the tiny one that follows a
    /// live conversation, and is asked once for each piece.
    public func languageOdds(_ samples: [Float]) async throws -> (english: Double, hindustani: Double) {
        guard let context else { throw TranscriptionError.modelMissing(model.displayName) }
        let probabilities: [Float] = try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try AcousticLanguageIdentifier.runDetection(context: context, samples: samples, threads: 4).probabilities }) }
        }
        return (AcousticLanguageIdentifier.mass(of: probabilities, over: AcousticLanguageIdentifier.englishCodes),
                AcousticLanguageIdentifier.mass(of: probabilities, over: AcousticLanguageIdentifier.hindustaniCodes))
    }

    private var activeCancellation: CancellationFlag?

    public func cancelCurrentInference() {
        activeCancellation?.cancel()
        isCancelled = true
    }

    /// Encoder context in whisper's internal units.
    ///
    /// The encoder always processes a fixed 30 s window at 1500 units, so a
    /// three-second utterance pays for twenty-seven seconds of silence.
    /// Shrinking it to fit is the single biggest latency win available here:
    /// measured on a 6.1 s Urdu clip, 1500 took 1.80 s and 750 took 0.99 s
    /// for **byte-identical text**. 500 was faster still but corrupted the
    /// timestamps, so 768 is the floor — comfortably clear of where that
    /// started, and still covering roughly 15 s of audio.
    static func audioContextSize(forDuration duration: TimeInterval) -> Int32 {
        guard duration > 0 else { return 0 }
        let unitsPerSecond = 1500.0 / 30.0
        let needed = duration * unitsPerSecond + 250
        if needed >= 1500 { return 0 }          // 0 means "use the full window"
        return Int32(max(768, needed.rounded(.up)))
    }

    private struct RawSegment {
        let text: String
        let start: TimeInterval
        let end: TimeInterval
        let confidence: Double?
    }

    private static func runInference(context: WhisperContextBox,
                                     samples: [Float],
                                     languageCode: String,
                                     audioContext: Int32,
                                     prompt: String?,
                                     cancellation: CancellationFlag) throws -> [RawSegment] {
        // See `InferenceActivity`: the process must not free ggml's Metal
        // device while this graph is on the GPU.
        try InferenceActivity.shared.withRegistration {
            try runInferenceUnguarded(context: context, samples: samples,
                                      languageCode: languageCode, audioContext: audioContext,
                                      prompt: prompt, cancellation: cancellation)
        }
    }

    private static func runInferenceUnguarded(context: WhisperContextBox,
                                              samples: [Float],
                                              languageCode: String,
                                              audioContext: Int32,
                                              prompt: String?,
                                              cancellation: CancellationFlag) throws -> [RawSegment] {
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        // Leave a core for the Apple engine and the UI. Greedy sampling on
        // this model is already accurate enough on the test material that
        // beam search only buys latency.
        params.n_threads = Int32(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.print_special = false
        params.translate = false
        params.no_timestamps = false
        params.single_segment = false
        params.audio_ctx = audioContext
        params.suppress_blank = true
        // Each utterance is routed independently, so carrying decoder state
        // across them would let one mis-routed utterance bias the next.
        params.no_context = true
        params.temperature = 0
        params.temperature_inc = 0.2
        params.entropy_thold = 2.4
        params.logprob_thold = -1.0
        params.no_speech_thold = 0.6

        return try languageCode.withCString { languagePointer in
            params.language = languagePointer
            params.detect_language = false

            let abort: @convention(c) (UnsafeMutableRawPointer?) -> Bool = { userData in
                guard let userData else { return false }
                return Unmanaged<CancellationFlag>
                    .fromOpaque(userData).takeUnretainedValue().isCancelled
            }
            params.abort_callback = abort
            params.abort_callback_user_data = Unmanaged.passUnretained(cancellation).toOpaque()

            let withPrompt: (UnsafePointer<CChar>?) throws -> [RawSegment] = { promptPointer in
                params.initial_prompt = promptPointer
                let status = samples.withUnsafeBufferPointer { buffer in
                    whisper_full(context.pointer, params, buffer.baseAddress, Int32(buffer.count))
                }
                if cancellation.isCancelled { throw TranscriptionError.cancelled }
                guard status == 0 else { throw TranscriptionError.inferenceFailed(status) }

                var output: [RawSegment] = []
                let count = whisper_full_n_segments(context.pointer)
                for index in 0..<count {
                    guard let raw = whisper_full_get_segment_text(context.pointer, index) else { continue }
                    let text = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    // Centisecond units, per whisper.cpp's convention.
                    let start = Double(whisper_full_get_segment_t0(context.pointer, index)) / 100
                    let end = Double(whisper_full_get_segment_t1(context.pointer, index)) / 100
                    let tokens = whisper_full_n_tokens(context.pointer, index)
                    var probabilitySum = 0.0
                    var counted = 0
                    for token in 0..<tokens {
                        let p = whisper_full_get_token_p(context.pointer, index, token)
                        if p.isFinite { probabilitySum += Double(p); counted += 1 }
                    }
                    output.append(RawSegment(
                        text: text,
                        start: start,
                        end: end,
                        confidence: counted > 0 ? probabilitySum / Double(counted) : nil))
                }
                return output
            }

            if let prompt, !prompt.isEmpty {
                return try prompt.withCString { try withPrompt($0) }
            }
            return try withPrompt(nil)
        }
    }

    // MARK: Whole-file and streaming paths

    /// Transcribes a complete recording, letting whisper place its own
    /// segment boundaries.
    ///
    /// Uses the full 30 s encoder window because the timestamps matter here —
    /// this is what feeds SRT and WebVTT export — and there is no latency
    /// budget to protect.
    public func transcribeWholeAudio(samples: [Float],
                                     language: TranscriptLanguage,
                                     startMediaTime: TimeInterval = 0,
                                     source: AudioSource? = nil) async throws -> [TranscriptSegment] {
        guard let context else { throw TranscriptionError.modelMissing(model.displayName) }
        guard !samples.isEmpty else { return [] }

        let code = language.whisperCode
        let identifier = self.identifier
        let localeIdentifier = language.localeIdentifier
        let effectiveSource = source ?? self.source
        let cancellationFlag = CancellationFlag()
        activeCancellation = cancellationFlag

        let startedAt = Date()
        let raw: [RawSegment] = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try Self.runInference(
                        context: context, samples: samples, languageCode: code,
                        audioContext: 0, prompt: nil, cancellation: cancellationFlag))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        lastInferenceSeconds = elapsed
        totalInferenceSeconds += elapsed
        inferenceCount += 1
        activeCancellation = nil

        return raw.map { segment in
            TranscriptSegment(text: segment.text,
                              startMediaTime: startMediaTime + segment.start,
                              endMediaTime: startMediaTime + segment.end,
                              localeIdentifier: localeIdentifier,
                              confidence: segment.confidence,
                              source: effectiveSource,
                              isFinal: true,
                              engineIdentifier: identifier)
        }
    }

    public func consume(_ buffer: AVAudioPCMBuffer, at time: CMTime) async {
        guard let channel = buffer.floatChannelData?[0] else { return }
        if streamingStartTime == nil {
            streamingStartTime = CMTimeGetSeconds(time)
        }
        streamingBuffer.append(contentsOf:
            UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    public func results() -> AsyncStream<TranscriptSegment> {
        let (stream, continuation) = AsyncStream<TranscriptSegment>.makeStream()
        resultsContinuation = continuation
        return stream
    }

    /// Streaming-mode flush. `language = .english` is not a guess about the
    /// content: this path is only reached when whisper is used as the sole
    /// engine, in which case there is no router to consult and the caller is
    /// expected to have set the language another way.
    public func finalize() async throws {
        defer {
            resultsContinuation?.finish()
            resultsContinuation = nil
            streamingBuffer = []
            streamingStartTime = nil
        }
        guard !streamingBuffer.isEmpty else { return }
        let segments = try await transcribeWholeAudio(
            samples: streamingBuffer,
            language: .english,
            startMediaTime: streamingStartTime ?? 0)
        for segment in segments { resultsContinuation?.yield(segment) }
    }

    public func teardown() async {
        cancelCurrentInference()
        resultsContinuation?.finish()
        resultsContinuation = nil
        streamingBuffer = []
        streamingStartTime = nil
        if let context {
            let box = context
            self.context = nil
            await withCheckedContinuation { continuation in
                queue.async {
                    // Skipped once the process has sealed; see the same guard
                    // in `AcousticLanguageIdentifier.teardown`.
                    if InferenceActivity.shared.begin() {
                        whisper_free(box.pointer)
                        InferenceActivity.shared.end()
                    }
                    continuation.resume()
                }
            }
        }
    }

    // MARK: Logging

    private static let logSuppressionInstalled = OSAllocatedUnfairLock(initialState: false)

    /// Routes ggml's very chatty stderr output into the unified log.
    ///
    /// Left unredirected, loading a model prints about forty lines of tensor
    /// bookkeeping, which drowns the app's own diagnostics and, worse, would
    /// interleave with the verification harness's stdout.
    ///
    /// Shared with `AcousticLanguageIdentifier`: the ggml log callback is
    /// process-global, so whichever loads a model first must install it.
    static func installLogSuppressionOnce() {
        let alreadyDone = logSuppressionInstalled.withLock { done -> Bool in
            if done { return true }
            done = true
            return false
        }
        guard !alreadyDone else { return }
        whisper_log_set({ level, text, _ in
            guard let text else { return }
            let message = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { return }
            let logger = Logger(subsystem: "com.scribe.app", category: "whisper.cpp")
            if level.rawValue >= GGML_LOG_LEVEL_ERROR.rawValue {
                logger.error("\(message, privacy: .public)")
            } else {
                logger.debug("\(message, privacy: .public)")
            }
        }, nil)
    }
}

/// Confines the non-`Sendable` `whisper_context` pointer to the inference
/// queue. `@unchecked` is accurate rather than lazy: the guarantee is that
/// every dereference happens on `WhisperEngine.queue`, which the compiler
/// cannot express and the actor enforces by construction.
final class WhisperContextBox: @unchecked Sendable {
    let pointer: OpaquePointer
    init(pointer: OpaquePointer) { self.pointer = pointer }
}

/// Cancellation token readable from whisper.cpp's C abort callback, which
/// runs on the inference thread between decoder steps.
final class CancellationFlag: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)
    var isCancelled: Bool { lock.withLock { $0 } }
    func cancel() { lock.withLock { $0 = true } }
}
