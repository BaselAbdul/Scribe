import AVFoundation
import CoreMedia
import Foundation
import os
import ScribeCore
#if canImport(Speech)
import Speech
#endif

/// The part of a speech watch the capture layer needs, without the OS version
/// floor attached.
///
/// `SpeechDetector` is macOS 26 only, and `RecordingEngine` supports 14.4. A
/// stored property of the concrete type would push `@available` onto the
/// engine, its `init`, and every path that touches capture teardown — for a
/// feature whose absence just means Always Listening judges a conversation on
/// the microphone alone, exactly as it did before. So the version check happens
/// once, in `makeSystemSpeechWatch()`, and everything downstream holds an
/// optional protocol reference where `nil` means "this OS cannot do it".
public protocol SystemSpeechWatching: AnyObject, Sendable {
    /// Realtime-safe. Interleaved Float32 frames from a capture callback.
    func append(_ samples: UnsafePointer<Float>, frames: Int, channels: Int)
    /// Whether speech has been reported since the last call, clearing it.
    func takeSpeechObserved() -> Bool
    var resultCount: Int { get }
    var speechResultCount: Int { get }
    var lastFailure: String? { get }
    func start() async throws
    func stop() async
}

/// A speech watch if this OS has one, `nil` otherwise.
public func makeSystemSpeechWatch(inputSampleRate: Double = 48_000)
    -> (any SystemSpeechWatching)? {
    guard #available(macOS 26, iOS 26, *) else { return nil }
    return try? SystemSpeechWatch(inputSampleRate: inputSampleRate)
}

/// Answers one question about system audio, continuously: is somebody talking?
///
/// Always Listening needs this because a conversation judged on the microphone
/// alone closes 25 s into the part of a call where the user is listening rather
/// than speaking. The obvious fix — hold the conversation open while system
/// audio is loud — is the wrong one and was refused: music, a video, or a
/// notification chime would keep it open indefinitely and fill the disk with a
/// recording of a playlist. So the question asked here is about *speech*, not
/// about loudness.
///
/// The evidence used is recognised words. A `SpeechTranscriber` runs over
/// system audio, and any result carrying text means somebody said something.
/// That is a stricter test than a voice-activity detector, not a looser one:
/// a VAD asks whether the waveform looks speech-shaped, and this asks whether a
/// recogniser could make words out of it.
///
/// ## Why not `SpeechDetector`, which is the obvious answer
///
/// Because it does not work here, and both halves of that were measured rather
/// than assumed.
///
/// First, it cannot run on its own. `SpeechAnalyzer.prepareToAnalyze` **traps**
/// when a detector is the only module:
///
///     Speech/SpeechDetector.swift:230: Fatal error:
///     Cannot create SpeechDetector-only worker; use with a transcriber module
///
/// A Swift assertion inside the framework is not catchable, so no error
/// handling survives it. This was written the obvious way first and took the
/// app down the first time a conversation opened. Five configurations were then
/// tried — detector alone, `reportResults: false`, the convenience initialiser,
/// detector alone with a locale reserved, and transcriber-plus-detector — and
/// only the last prepares at all.
///
/// Second, and decisively: with the analyzer running correctly and a
/// transcriber alongside it producing 78 correct results over 15.7 s of speech,
/// `SpeechDetector.results` produced **zero** results. Its stream opens, stays
/// empty, and closes normally. Retried at `.low`, `.medium` and `.high`
/// sensitivity and with the detector both first and second in the module array:
/// zero every time. It is inert on this OS build, so it was removed rather than
/// carried as a module that costs something and reports nothing.
///
/// Since the detector required a transcriber anyway, using the transcriber's
/// own results costs nothing that was not already being paid.
///
/// ## What it discriminates, measured
///
/// | material | duration | results |
/// |---|---|---|
/// | English speech | 15.7 s | 78 |
/// | instrumental music | 100 s | **0** |
/// | Urdu speech | 3.6 s | 2 |
/// | Hindi speech | 3.8 s | 16 |
///
/// The music row is the one that matters, and it is why this is not a loudness
/// gate. The Urdu and Hindi rows matter for a different reason: the recogniser
/// is `en_US` and transcribes those languages as nonsense, but it still
/// *produces results*, which is all that is being asked of it. A call in
/// another language keeps its conversation open on garbage text, which is the
/// correct outcome from the wrong words.
///
/// The residual limitation, stated plainly: this has been measured on
/// instrumental music, not on singing. Sung words are words, and a recogniser
/// may well transcribe them — so a conversation left open while somebody plays
/// vocal music could be held open by it. The protections against that are the
/// ones that already exist: only the microphone can *open* a conversation, so
/// this can only extend one the user was already part of.
///
/// ## Cost
///
/// A `SpeechTranscriber` only exists as a module on a running `SpeechAnalyzer`,
/// so this means keeping a recognition graph alive — and keeping one alive for
/// every hour the mode is merely *armed* is exactly the battery and thermal
/// bill that per-conversation transcription was designed to avoid. This type is
/// therefore built and torn down per conversation, which on a normal day is a
/// small fraction of an armed one, and nothing here runs while the mode is
/// idle. `AlwaysListeningController` must keep it that way.
///
/// It also holds one of the five global locale reservations while it runs, and
/// gives it back when the conversation ends.
///
/// The cheaper alternative, not taken: `SoundAnalysis`'s built-in classifier
/// has explicit `speech` and `music` classes and needs no ASR model at all. It
/// would answer this question for a fraction of the cost, and it would settle
/// the singing question properly. It is a different framework with different
/// failure modes, and swapping to it is a considered change rather than a
/// detail of this one.
@available(macOS 26, iOS 26, *)
public final class SystemSpeechWatch: SystemSpeechWatching, @unchecked Sendable {

    private let log = Logger(subsystem: "com.scribe.app", category: "SystemSpeechWatch")

    /// The same realtime-safe capture bridge the transcription path uses: the
    /// audio-thread half downmixes into a preallocated ring and nothing else,
    /// and the resampling to 16 kHz happens on the drain task.
    ///
    /// Reused rather than reimplemented specifically for its half-second block
    /// quantisation, which is not a stylistic choice: feeding an analyzer
    /// whatever had accumulated since the last tick made it fail with "Audio
    /// input timestamp overlaps or precedes prior audio input" and tear the
    /// result stream down mid-recording. That finding is documented on
    /// `TranscriptionAudioFeed.outputBlockSize`.
    private let feed: TranscriptionAudioFeed

    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzerFormat: AVAudioFormat?
    private var pumpTask: Task<Void, Never>?
    private var collectorTask: Task<Void, Never>?
    /// The locale this reserved, so teardown gives it back. Reservations are a
    /// global resource capped at five and demonstrably outlive the process that
    /// took them.
    private var reservedLocale: Locale?

    private struct State {
        /// Set by the collector, cleared by whoever reads it. Latching rather
        /// than instantaneous so a caller polling ten times a second cannot
        /// miss a verdict that arrived between two polls — results arrive
        /// in bursts, and a missed burst here would close a conversation
        /// that should have stayed open.
        var speechSinceLastRead = false
        /// Wall-clock time of the most recent affirmative verdict, for
        /// reporting rather than for deciding.
        var lastSpeechAt: Date?
        var resultCount = 0
        var speechResultCount = 0
        var failure: String?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Media time handed to the analyzer, in seconds. Monotonic across the
    /// whole conversation because the analyzer rejects input that goes
    /// backwards.
    private var mediaCursor: TimeInterval = 0

    /// `inputSampleRate` defaults to the capture layer's canonical 48 kHz.
    /// Named as a number rather than as `AudioFormats.sampleRate` because that
    /// lives in `ScribeAudio`, which depends on this target rather than the
    /// other way round.
    public init(inputSampleRate: Double = 48_000) throws {
        // Ten seconds of ring. Sized for the analyzer's own startup rather
        // than for the steady state, and much smaller than the transcription
        // path's thirty because nothing here has a 574 MB model to map — and
        // because audio dropped during startup costs nothing that matters. The
        // conversation has only just opened, which means the microphone just
        // heard speech, which means the split gap is nowhere near expiring.
        self.feed = try TranscriptionAudioFeed(inputSampleRate: inputSampleRate,
                                               capacitySeconds: 10)
    }

    /// Whether this can run at all on this OS. `false` means Always
    /// Listening falls back to judging on the microphone alone, which is the
    /// behaviour that shipped before this existed.
    public static var isAvailable: Bool {
        if #available(macOS 26, iOS 26, *) { return true }
        return false
    }

    // MARK: - Lifecycle

    /// Builds the analyzer and starts consuming. Throws rather than degrading:
    /// the caller decides what a missing watch means, and silently pretending
    /// the far end is never talking would be the worse default to bake in
    /// here.
    public func start() async throws {
        guard analyzer == nil else { return }

        let resolved = try await LocaleReservationManager.shared.reserve(
            Locale(identifier: "en_US"))
        reservedLocale = resolved

        // `.volatileResults` and `.fastResults` are what make this a liveness
        // signal rather than a lagging one. Final results arrive every few
        // seconds; volatile ones arrive several times a second, and the
        // question being asked — is anybody talking right now — wants the
        // earliest possible yes. Measured at 78 results over 15.7 s of speech.
        //
        // No attribute options. Confidence and time ranges are real work and
        // nothing here reads them: the only thing this cares about is whether a
        // result carries any text at all.
        let transcriber = SpeechTranscriber(locale: resolved,
                                            transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [])

        let modules: [any SpeechModule] = [transcriber]
        try await LocaleReservationManager.shared.ensureAssetsInstalled(for: modules)

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            throw TranscriptionError.engineUnavailable(
                "no audio format is compatible with \(resolved.identifier); its speech "
                + "assets are probably not installed")
        }
        analyzerFormat = format

        let analyzer = SpeechAnalyzer(modules: modules)
        try await analyzer.prepareToAnalyze(in: format)

        let (inputStream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        inputContinuation = continuation
        try await analyzer.start(inputSequence: inputStream)

        self.analyzer = analyzer
        self.transcriber = transcriber
        mediaCursor = 0
        feed.reset()
        feed.setEnabled(true)

        collectorTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    self?.handle(result)
                }
            } catch {
                self?.noteFailure(error.localizedDescription)
            }
        }

        pumpTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.pump(format: format)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }

        log.info("""
            system speech watch started on \(resolved.identifier, privacy: .public) \
            at \(Int(format.sampleRate), privacy: .public) Hz
            """)
    }

    /// Realtime-safe. Called from the system-audio tap's IOProc with
    /// interleaved Float32 frames.
    public func append(_ samples: UnsafePointer<Float>, frames: Int, channels: Int) {
        feed.append(samples, frames: frames, channels: channels)
    }

    public func stop() async {
        feed.setEnabled(false)
        pumpTask?.cancel()
        pumpTask = nil
        inputContinuation?.finish()
        inputContinuation = nil
        // Cancelled rather than awaited. Nothing downstream wants the last
        // verdict — the conversation this was watching is already over — and
        // `finalizeAndFinishThroughEndOfInput` would be pure latency on the
        // path that reopens the microphone.
        collectorTask?.cancel()
        collectorTask = nil
        if let analyzer {
            await analyzer.cancelAndFinishNow()
        }
        analyzer = nil
        transcriber = nil
        analyzerFormat = nil
        // Unconditional, and last. A reservation left behind permanently
        // shrinks a five-slot global budget for every app on the machine until
        // something else releases it, and one taken per conversation would do
        // that within a morning.
        if let reservedLocale {
            await LocaleReservationManager.shared.release(reservedLocale)
        }
        reservedLocale = nil
        log.info("""
            system speech watch stopped: \
            \(self.resultCount, privacy: .public) result(s), \
            \(self.speechResultCount, privacy: .public) with speech
            """)
    }

    // MARK: - Reading the verdict

    /// Whether speech has been reported since this was last called, clearing
    /// the flag.
    ///
    /// Consuming rather than sampling, because the two failure modes are not
    /// symmetric. Missing a verdict closes a conversation while somebody is
    /// still talking, which loses audio that cannot be recovered; carrying one
    /// an extra tick keeps a conversation open a tenth of a second longer than
    /// strictly needed, against a gap of 25 seconds. So this errs towards
    /// noticing.
    @discardableResult
    public func takeSpeechObserved() -> Bool {
        state.withLock { s in
            defer { s.speechSinceLastRead = false }
            return s.speechSinceLastRead
        }
    }

    /// Results seen, and how many carried text. A watch with results but no
    /// text is hearing music or silence; one with no results at all is not
    /// being fed. Those are the two ways this can look wrong, they look
    /// identical from outside, and they have completely different causes.
    public var resultCount: Int { state.withLock { $0.resultCount } }
    public var speechResultCount: Int { state.withLock { $0.speechResultCount } }
    public var lastSpeechAt: Date? { state.withLock { $0.lastSpeechAt } }
    public var lastFailure: String? { state.withLock { $0.failure } }

    // MARK: - Private

    /// A result carrying text is somebody talking.
    ///
    /// The emptiness check is not a formality: volatile results arrive with
    /// nothing in them at the edges of an utterance, and counting one of those
    /// as speech would let the recogniser's own churn hold a conversation open
    /// through silence, which is the loudness gate this exists to avoid wearing
    /// a different hat.
    private func handle(_ result: SpeechTranscriber.Result) {
        let text = String(result.text.characters)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        state.withLock { s in
            s.resultCount += 1
            guard !text.isEmpty else { return }
            s.speechResultCount += 1
            s.speechSinceLastRead = true
            s.lastSpeechAt = Date()
        }
    }

    private func noteFailure(_ description: String) {
        state.withLock { $0.failure = description }
        log.error("system speech stream failed: \(description, privacy: .public)")
    }

    /// Moves whatever the tap has written into the analyzer, in half-second
    /// blocks on a monotonic media clock.
    private func pump(format: AVAudioFormat) {
        guard let continuation = inputContinuation, let chunk = feed.drain() else { return }
        let rate = TranscriptionAudioFormat.sampleRate
        let stride = Int(rate * 0.5)
        var offset = 0
        while offset < chunk.samples.count {
            let end = min(offset + stride, chunk.samples.count)
            let slice = Array(chunk.samples[offset..<end])
            if let buffer = AudioBufferBridge.int16Buffer(from: slice, format: format) {
                continuation.yield(AnalyzerInput(
                    buffer: buffer,
                    bufferStartTime: CMTime(seconds: mediaCursor, preferredTimescale: 16_000)))
                mediaCursor += Double(slice.count) / rate
            }
            offset = end
        }
    }
}
