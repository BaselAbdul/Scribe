import AVFoundation
import Foundation
import ScribeCore
import os

/// Combines the microphone and system-audio streams into one stereo mix.
///
/// The two sources are driven by different clocks — the mic by the input
/// device, the tap by the output device's aggregate — so they cannot be summed
/// sample for sample indefinitely. Each source writes into its own lock-free
/// ring buffer and this pulls a fixed chunk from both on a timer, which
/// decouples the two clock domains.
///
/// Residual drift is corrected by watching each ring buffer's fill level and
/// dropping or duplicating a *single frame at a zero crossing* per tick. At a
/// zero crossing there is no step discontinuity, so the correction is
/// inaudible, and one frame per 100 ms tick is enough to absorb far more drift
/// than two clocks on the same machine will ever produce. The per-source
/// tracks are written straight from their capture callbacks, so they stay
/// bit-exact regardless of what the mixer does here.
final class AudioMixer: @unchecked Sendable {

    typealias FrameHandler = (UnsafePointer<Float>, Int, Int) -> Void

    private let log = Logger(subsystem: "com.scribe.app", category: "AudioMixer")

    private let micBuffer: RingBuffer
    private let systemBuffer: RingBuffer
    private let systemChannels: Int

    private let tickSeconds: Double = 0.1
    private var framesPerTick: Int { Int(AudioFormats.sampleRate * tickSeconds) }

    /// Allow a quarter second of slack before treating a backlog as drift.
    private var highWaterFrames: Int { Int(AudioFormats.sampleRate * 0.25) }
    /// Beyond a second the backlog is not drift but a stall, and trimming one
    /// frame per tick would never catch up, so shed it in bulk.
    private var runawayFrames: Int { Int(AudioFormats.sampleRate * 1.0) }

    private let queue = DispatchQueue(label: "com.scribe.mixer", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var paused = false

    /// True while the microphone is muted and deliberately feeding nothing.
    ///
    /// Without this the drift corrector reads an empty mic ring as a clock
    /// running slow and duplicates a frame every tick, so a five-minute mute
    /// would report three thousand drift corrections that never happened. The
    /// mix itself is unaffected either way — an absent source sums as silence —
    /// but diagnostics that cry wolf are how real drift gets missed.
    private let suspendedMic = OSAllocatedUnfairLock(initialState: false)

    var micSuspended: Bool {
        get { suspendedMic.withLock { $0 } }
        set { suspendedMic.withLock { $0 = newValue } }
    }

    private let gains = OSAllocatedUnfairLock(initialState: Gains())
    private struct Gains {
        var mic: Float = 1.0
        var system: Float = 1.0
    }

    /// Level meters are read by the UI on the main thread every frame, so they
    /// cannot be plain vars written from the mixer queue.
    private let levels = OSAllocatedUnfairLock(initialState: Levels())
    struct Levels: Sendable {
        var micPeak: Float = 0
        var systemPeak: Float = 0
        var micRMS: Float = 0
        var systemRMS: Float = 0
    }

    /// Counts of drift corrections applied, for diagnostics.
    private let driftStats = OSAllocatedUnfairLock(initialState: DriftStats())
    struct DriftStats: Sendable {
        var framesDropped = 0
        var framesDuplicated = 0
        var bulkTrims = 0
    }

    var micGain: Float {
        get { gains.withLock { $0.mic } }
        set { gains.withLock { $0.mic = newValue } }
    }

    var systemGain: Float {
        get { gains.withLock { $0.system } }
        set { gains.withLock { $0.system = newValue } }
    }

    var currentLevels: Levels { levels.withLockUnchecked { $0 } }
    var currentDriftStats: DriftStats { driftStats.withLockUnchecked { $0 } }

    var onMixedFrames: FrameHandler?
    /// The same mix for the recogniser, with the call heard only once. See `EchoGate`. What is
    /// recorded is `onMixedFrames`, and knows nothing of this.
    var onFramesForListening: FrameHandler?
    /// How loud each side was in what has just been given to the recogniser, with the echo of
    /// the call already out of the microphone.
    var onSides: ((_ you: Float, _ others: Float) -> Void)?
    private var echoGate = EchoGate()
    private var lastOpen: Float = 1

    init(systemChannels: Int) {
        self.systemChannels = max(1, systemChannels)
        // Four seconds of slack per source; ample for a 100 ms pull cadence.
        let seconds = 4.0
        micBuffer = RingBuffer(capacity: Int(AudioFormats.sampleRate * seconds))
        systemBuffer = RingBuffer(
            capacity: Int(AudioFormats.sampleRate * seconds) * self.systemChannels)
    }

    // MARK: - Ingest

    func pushMic(_ samples: UnsafePointer<Float>, frames: Int, channels: Int) {
        if channels == 1 {
            micBuffer.write(samples, count: frames)
        } else {
            var mono = [Float](repeating: 0, count: frames)
            for f in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels { sum += samples[f * channels + c] }
                mono[f] = sum / Float(channels)
            }
            mono.withUnsafeBufferPointer { micBuffer.write($0.baseAddress!, count: frames) }
        }
    }

    func pushSystem(_ samples: UnsafePointer<Float>, frames: Int, channels: Int) {
        guard channels > 0 else { return }
        if channels == systemChannels {
            systemBuffer.write(samples, count: frames * channels)
        } else {
            var out = [Float](repeating: 0, count: frames * systemChannels)
            for f in 0..<frames {
                for c in 0..<systemChannels {
                    out[f * systemChannels + c] = samples[f * channels + min(c, channels - 1)]
                }
            }
            out.withUnsafeBufferPointer {
                systemBuffer.write($0.baseAddress!, count: frames * systemChannels)
            }
        }
    }

    // MARK: - Lifecycle

    func start() {
        stop()
        queue.sync { paused = false }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + tickSeconds, repeating: tickSeconds)
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func setPaused(_ value: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.paused = value
            if value {
                // Drop buffered audio so resuming does not splice in the
                // moments captured while the user thought it was paused.
                self.micBuffer.reset()
                self.systemBuffer.reset()
                self.levels.withLockUnchecked { $0 = Levels() }
            }
        }
    }

    // MARK: - Mix

    private func tick() {
        let n = framesPerTick

        // Bulk-shed a runaway backlog; drift proper is handled per frame below.
        let micBacklog = micBuffer.available - n
        if micBacklog > runawayFrames {
            micBuffer.discard(micBacklog - highWaterFrames)
            driftStats.withLockUnchecked { $0.bulkTrims += 1 }
        }
        let sysBacklog = (systemBuffer.available / systemChannels) - n
        if sysBacklog > runawayFrames {
            systemBuffer.discard((sysBacklog - highWaterFrames) * systemChannels)
            driftStats.withLockUnchecked { $0.bulkTrims += 1 }
        }

        // Decide this tick's correction: read one extra frame when running a
        // backlog, one fewer when starved, then refit to exactly n frames.
        let micRead = micSuspended
            ? n
            : correctionAdjustedCount(backlog: micBuffer.available - n, target: n)
        let sysRead = correctionAdjustedCount(backlog: sysBacklog, target: n)

        var mic = [Float](repeating: 0, count: micRead)
        var sys = [Float](repeating: 0, count: sysRead * systemChannels)
        let micReal = micBuffer.read(into: &mic, count: micRead)
        let sysReal = systemBuffer.read(into: &sys, count: sysRead * systemChannels)

        if micRead != n { mic = refit(mic, channels: 1, from: micRead, to: n) }
        if sysRead != n { sys = refit(sys, channels: systemChannels, from: sysRead, to: n) }

        var micPeak: Float = 0, micSumSq: Float = 0
        for i in 0..<min(micReal, mic.count) {
            let v = mic[i]
            micPeak = max(micPeak, abs(v))
            micSumSq += v * v
        }
        var sysPeak: Float = 0, sysSumSq: Float = 0
        for i in 0..<min(sysReal, sys.count) {
            let v = sys[i]
            sysPeak = max(sysPeak, abs(v))
            sysSumSq += v * v
        }
        levels.withLockUnchecked {
            $0.micPeak = micPeak
            $0.systemPeak = sysPeak
            $0.micRMS = micReal > 0 ? (micSumSq / Float(micReal)).squareRoot() : 0
            $0.systemRMS = sysReal > 0 ? (sysSumSq / Float(sysReal)).squareRoot() : 0
        }

        guard !paused, micReal > 0 || sysReal > 0 else { return }

        let g = gains.withLock { $0 }

        // Sum into interleaved stereo with a soft limiter, so two hot sources
        // cannot clip the mix.
        var out = [Float](repeating: 0, count: n * 2)
        for f in 0..<n {
            let m = mic[f] * g.mic
            let l = sys[f * systemChannels] * g.system
            let r = (systemChannels >= 2 ? sys[f * systemChannels + 1] : sys[f * systemChannels]) * g.system
            out[f * 2] = softClip(m + l)
            out[f * 2 + 1] = softClip(m + r)
        }

        out.withUnsafeBufferPointer { ptr in
            onMixedFrames?(ptr.baseAddress!, n, 2)
        }

        guard let onFramesForListening else { return }
        let call = (0..<n).map { (sys[$0 * systemChannels] + (systemChannels >= 2 ? sys[$0 * systemChannels + 1] : sys[$0 * systemChannels])) / 2 }
        let open = echoGate.gains(microphone: mic, call: call)
        if let onSides {
            let step = max(1, n / max(1, open.count))
            var you: Float = 0, others: Float = 0
            for f in 0..<n { let m = mic[f] * (open.isEmpty ? 1 : open[min(f / step, open.count - 1)]); you += m * m; others += call[f] * call[f] }
            onSides((you / Float(n)).squareRoot(), (others / Float(n)).squareRoot())
        }
        if open.contains(where: { $0 < 1 }) {
            let step = n / open.count
            var now = lastOpen
            for f in 0..<n {
                // Over some milliseconds, because a sudden change is a click.
                now += max(-0.005, min(0.005, open[min(f / step, open.count - 1)] - now))
                let m = mic[f] * g.mic * now
                let l = sys[f * systemChannels] * g.system
                let r = (systemChannels >= 2 ? sys[f * systemChannels + 1] : sys[f * systemChannels]) * g.system
                out[f * 2] = softClip(m + l)
                out[f * 2 + 1] = softClip(m + r)
            }
            lastOpen = now
        } else { lastOpen = 1 }
        out.withUnsafeBufferPointer { onFramesForListening($0.baseAddress!, n, 2) }
    }

    // The four helpers below are `internal` rather than `private` so that
    // `AudioMixerDriftTests` can drive them directly. They are the whole of the
    // drift-correction logic and they are pure functions of their arguments;
    // reaching them only through a 100 ms timer would make the tests slow,
    // flaky, and unable to cover the cases that matter — a backlog that is
    // exactly at the threshold, a chunk with no zero crossing in it, a
    // one-frame chunk.

    /// One frame of correction per tick, in the direction the fill level says.
    func correctionAdjustedCount(backlog: Int, target: Int) -> Int {
        if backlog > highWaterFrames { return target + 1 }   // clock running fast: drop one
        if backlog < -highWaterFrames { return target - 1 }  // clock running slow: duplicate one
        return target
    }

    /// Drops or duplicates exactly one frame so `src` becomes `to` frames long,
    /// choosing the quietest zero crossing available so the edit is inaudible.
    func refit(_ src: [Float], channels: Int, from: Int, to: Int) -> [Float] {
        guard from != to, from > 2, to > 0 else {
            var padded = src
            padded.append(contentsOf: [Float](repeating: 0,
                                              count: max(0, to * channels - src.count)))
            return Array(padded.prefix(to * channels))
        }

        let cut = bestZeroCrossing(src, channels: channels, frames: from)
        var out = [Float]()
        out.reserveCapacity(to * channels)

        if to < from {
            // Drop the frame at `cut`.
            for f in 0..<from where f != cut {
                for c in 0..<channels { out.append(src[f * channels + c]) }
            }
            driftStats.withLockUnchecked { $0.framesDropped += 1 }
        } else {
            // Duplicate the frame at `cut`.
            for f in 0..<from {
                for c in 0..<channels { out.append(src[f * channels + c]) }
                if f == cut {
                    for c in 0..<channels { out.append(src[f * channels + c]) }
                }
            }
            driftStats.withLockUnchecked { $0.framesDuplicated += 1 }
        }

        if out.count < to * channels {
            out.append(contentsOf: [Float](repeating: 0, count: to * channels - out.count))
        }
        return Array(out.prefix(to * channels))
    }

    /// Index of the frame with the smallest absolute amplitude, i.e. the point
    /// closest to a zero crossing. Searches the interior only, so the chunk
    /// boundaries are never disturbed.
    func bestZeroCrossing(_ samples: [Float], channels: Int, frames: Int) -> Int {
        var bestIndex = frames / 2
        var bestEnergy = Float.greatestFiniteMagnitude
        for f in 1..<(frames - 1) {
            var energy: Float = 0
            for c in 0..<channels { energy += abs(samples[f * channels + c]) }
            if energy < bestEnergy {
                bestEnergy = energy
                bestIndex = f
                if energy == 0 { break }
            }
        }
        return bestIndex
    }

    /// Gentle cubic soft clip: near-transparent at low level, compressive as it
    /// approaches full scale, and hard-bounded at +/-1.
    ///
    /// The 1.5 scaling is not cosmetic. The raw `x - x³/3` curve peaks at 2/3
    /// when x is 1, so clamping the outside branches to +/-1 would put a 0.33
    /// step discontinuity at the transition — audible as a click on exactly
    /// the loud passages the limiter exists to tame. Scaled by 1.5 the curve
    /// meets the clamp continuously.
    @inline(__always)
    func softClip(_ x: Float) -> Float {
        if x >= 1 { return 1 }
        if x <= -1 { return -1 }
        return 1.5 * (x - (x * x * x) / 3)
    }
}
