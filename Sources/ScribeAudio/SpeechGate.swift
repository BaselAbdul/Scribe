#if os(macOS)
import AVFoundation
import Foundation
import os
import ScribeCore
import ScribeTranscribe

/// Listens to the microphone without recording it.
///
/// This is the half of Always Listening that runs while nothing is happening,
/// which on a normal day is nearly all of it. It opens no files, creates no
/// session and writes nothing to disk; it measures the room and keeps the last
/// couple of seconds in memory so that when somebody does start talking, the
/// recording can begin slightly in the past.
///
/// It is deliberately not a recording pipeline and must not become one. The
/// moment speech is detected it hands its pre-roll to `RecordingEngine` and
/// gets out of the way, so there is exactly one thing in this app that knows
/// how to write audio to disk.
final class SpeechGate {

    /// The audio-thread half. `MicCapture` calls into this from its tap, which
    /// is a realtime thread that must not touch main-actor state or allocate
    /// unpredictably, so everything it needs lives here behind a lock.
    private final class Monitor: @unchecked Sendable {
        let preRoll: RingBuffer
        private let frameSamples: Int
        private let state = OSAllocatedUnfairLock(initialState: State())
        private struct State {
            var pending: [Float] = []
            var energies: [Double] = []
        }

        init(preRollSeconds: TimeInterval, frameSeconds: TimeInterval) {
            preRoll = RingBuffer(capacity: max(1, Int(AudioFormats.sampleRate * preRollSeconds)))
            frameSamples = max(1, Int(AudioFormats.sampleRate * frameSeconds))
        }

        func ingest(_ samples: UnsafePointer<Float>, frames: Int) {
            preRoll.write(samples, count: frames)
            let copy = Array(UnsafeBufferPointer(start: samples, count: frames))
            state.withLockUnchecked { s in
                s.pending.append(contentsOf: copy)
                while s.pending.count >= frameSamples {
                    let frame = Array(s.pending[0..<frameSamples])
                    s.pending.removeFirst(frameSamples)
                    // The same RMS the language router's silence gate uses, so
                    // "is anyone talking" is answered one way in this app.
                    s.energies.append(AcousticLanguageIdentifier.speechEnergy(frame))
                }
            }
        }

        /// Hands over the frames measured since the last call.
        ///
        /// Drained by a poll rather than pushed from the tap: pushing would put
        /// a main-actor hop inside a realtime callback ten times a second for
        /// as long as the mode is armed, and the consumer is a timer anyway.
        func drainEnergies() -> [Double] {
            state.withLockUnchecked { s in
                defer { s.energies.removeAll(keepingCapacity: true) }
                return s.energies
            }
        }

        func reset() {
            preRoll.reset()
            state.withLockUnchecked { s in
                s.pending.removeAll(keepingCapacity: true)
                s.energies.removeAll(keepingCapacity: true)
            }
        }
    }

    private let log = Logger(subsystem: "com.scribe.app", category: "SpeechGate")
    private let monitor: Monitor
    private var capture: MicCapture?

    private(set) var isRunning = false

    init(tuning: AlwaysListeningTuning) {
        monitor = Monitor(preRollSeconds: tuning.preRollSeconds,
                          frameSeconds: tuning.frameSeconds)
    }

    deinit { capture?.stop() }

    func start(deviceUID: String?) throws {
        guard !isRunning else { return }
        monitor.reset()
        let capture = MicCapture()
        let monitor = self.monitor
        try capture.start(deviceUID: deviceUID) { samples, frames, channels in
            // `MicCapture` always emits mono at the canonical rate, so there is
            // no channel folding to do here. Asserting it rather than assuming
            // it, cheaply: a stereo frame count would silently halve the
            // measured energy and double the pre-roll's apparent length.
            guard channels == 1 else { return }
            monitor.ingest(samples, frames: frames)
        }
        self.capture = capture
        isRunning = true
        log.info("listening gate started")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        capture?.stop()
        capture = nil
        log.info("listening gate stopped")
    }

    /// Energy frames measured since the last poll.
    func drainEnergies() -> [Double] {
        guard isRunning else { return [] }
        return monitor.drainEnergies()
    }

    /// The last couple of seconds of audio, oldest first.
    ///
    /// Read at the moment a conversation opens. It contains the speech that
    /// triggered the onset — which by then is `onsetSeconds` old — plus
    /// whatever came before it, which is what stops a recording from beginning
    /// half way through the first word.
    func preRollSamples() -> [Float] {
        monitor.preRoll.snapshot()
    }

    /// How many times the tap has fired, so a gate that was started but is
    /// receiving nothing can be told apart from a quiet room.
    var callbackCount: Int { capture?.callbackCount ?? 0 }
}
#endif
