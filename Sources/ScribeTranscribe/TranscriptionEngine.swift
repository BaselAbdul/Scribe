import AVFoundation
import CoreMedia
import Foundation
import ScribeCore

/// The swappable transcription back end.
///
/// Two implementations sit behind this: `AppleSpeechEngine`, which streams
/// English in real time and doubles as the language detector, and
/// `WhisperEngine`, which is the only thing on this machine that can produce
/// native Nastaliq or Devanagari. Both are actors because both own
/// non-Sendable state — a `SpeechAnalyzer` in one case, a `whisper_context`
/// in the other — that must never be touched from two threads.
///
/// `Actor` rather than a plain protocol so callers cannot accidentally build a
/// synchronous implementation that blocks the audio thread.
public protocol TranscriptionEngine: Actor {
    /// Whether this engine can run at all on this machine right now: OS
    /// version for the Apple engine, a downloaded model for whisper. Static
    /// so the UI can ask before paying to construct one.
    static var isAvailable: Bool { get }

    /// Stable name for the `engineIdentifier` on emitted segments, e.g.
    /// `apple.en_US`. Nonisolated so it can be read for logging without
    /// awaiting the actor.
    nonisolated var identifier: String { get }

    var supportedLanguages: [Locale] { get async }

    /// Loads models and gets ready to accept audio. Throws rather than
    /// silently degrading, because a transcriber that is quietly not running
    /// is worse than one that failed loudly.
    func prepare(languages: [Locale]) async throws

    /// Feeds one buffer of captured audio. `time` is **media** time, so it
    /// stays correct across pauses.
    func consume(_ buffer: AVAudioPCMBuffer, at time: CMTime) async

    /// Segments as they become available. Volatile results arrive with
    /// `isFinal == false` and are later superseded by a final one covering the
    /// same range.
    func results() -> AsyncStream<TranscriptSegment>

    /// Flushes everything still in flight and closes the result stream.
    func finalize() async throws

    /// Releases every resource, including locale reservations. Safe to call
    /// twice, and safe to call after `finalize()`.
    func teardown() async
}

/// Errors an engine can raise. Each one is phrased as something a user could
/// act on, because these strings reach the UI.
public enum TranscriptionError: LocalizedError, Sendable, Equatable {
    case engineUnavailable(String)
    case modelMissing(String)
    case assetInstallationFailed(String)
    case localeUnsupported(String)
    case localeBudgetExhausted(Int)
    case audioConversionFailed(String)
    case inferenceFailed(Int32)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .engineUnavailable(let why):
            "This transcription engine is not available: \(why)"
        case .modelMissing(let name):
            "The \(name) model has not been downloaded yet."
        case .assetInstallationFailed(let why):
            "The speech model could not be installed: \(why)"
        case .localeUnsupported(let id):
            "\(id) is not one of the installed speech locales."
        case .localeBudgetExhausted(let max):
            // Says where to look, because the cause is usually not in this app.
            // The budget is machine-wide and reservations survive the process
            // that took them, so the culprit is often another copy of Scribe, a
            // verification run, or a process that has already exited.
            "All \(max) speech locale reservations on this Mac are in use, so "
            + "transcription cannot start. They are a system-wide budget shared "
            + "with every other app using speech recognition, and they outlive the "
            + "process that took them. Quitting and reopening Scribe releases the "
            + "ones it holds."
        case .audioConversionFailed(let why):
            "Audio could not be converted for transcription: \(why)"
        case .inferenceFailed(let code):
            "whisper.cpp inference failed with code \(code)."
        case .cancelled:
            "Transcription was cancelled."
        }
    }
}

/// One span of speech with its audio, as handed to whisper for a second
/// opinion.
///
/// The samples are already 16 kHz mono Float32 because that is what
/// `whisper_full` wants and what `SpeechAnalyzer` asks for, so the conversion
/// happens once at capture and is shared.
public struct Utterance: Sendable {
    public let id: UUID
    /// 16 kHz mono Float32, normalised to -1...1.
    public let samples: [Float]
    public let startMediaTime: TimeInterval
    public let source: AudioSource

    public var duration: TimeInterval {
        Double(samples.count) / TranscriptionAudioFormat.sampleRate
    }
    public var endMediaTime: TimeInterval { startMediaTime + duration }

    public init(id: UUID = UUID(),
                samples: [Float],
                startMediaTime: TimeInterval,
                source: AudioSource) {
        self.id = id
        self.samples = samples
        self.startMediaTime = startMediaTime
        self.source = source
    }
}

/// The one audio format the whole transcription path speaks.
///
/// 16 kHz mono is not a choice: it is what `whisper_full` requires and,
/// independently, what `SpeechAnalyzer.bestAvailableAudioFormat` returns for
/// every installed locale. Capture runs at 48 kHz stereo, so exactly one
/// conversion sits between them.
public enum TranscriptionAudioFormat {
    public static let sampleRate: Double = 16_000
    public static let channelCount: AVAudioChannelCount = 1

    /// Float32 non-interleaved, which is what whisper.cpp consumes.
    public static var float32Mono: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32,
                      sampleRate: sampleRate,
                      channels: channelCount,
                      interleaved: false)!
    }

    /// Int16 interleaved, which is the format `SpeechAnalyzer` reports as best
    /// available for en_US and every Indic locale on this machine.
    public static var int16Mono: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatInt16,
                      sampleRate: sampleRate,
                      channels: channelCount,
                      interleaved: true)!
    }
}
