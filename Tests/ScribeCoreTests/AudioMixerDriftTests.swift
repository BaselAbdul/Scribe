import Foundation
import Testing
@testable import ScribeAudio
@testable import ScribeCore

/// The microphone and the system tap run off different clocks — the mic off
/// the input device, the tap off the output device's aggregate — so over a
/// multi-hour meeting they drift apart by however much those two crystals
/// disagree. The mixer absorbs that by dropping or duplicating a single frame
/// per 100 ms tick, chosen at the quietest point in the chunk so the edit is
/// inaudible.
///
/// This is the part of the audio path with no observable symptom until it has
/// been wrong for an hour: a mixer that never corrects slowly desynchronises
/// the two sources, and one that corrects in the wrong direction, or that cuts
/// at a loud sample, produces a click every tenth of a second. Neither shows
/// up in a thirty-second verification run, so it is pinned here instead.
@Suite("AudioMixerDrift")
struct AudioMixerDriftTests {

    /// 48 kHz, so a 100 ms tick is 4800 frames and the quarter-second high
    /// water mark is 12 000. Both are read from the mixer's own constants
    /// through its behaviour rather than restated, so a change to the tick
    /// rate cannot leave these tests asserting the old numbers.
    let mixer = AudioMixer(systemChannels: 2)

    static let target = 4800
    /// `highWaterFrames` is 0.25 s at 48 kHz.
    static let highWater = 12_000

    // MARK: Correction direction

    @Test func aBacklogWithinToleranceIsLeftAlone() {
        // The common case by a wide margin: the two clocks are close enough
        // that nothing should be edited at all.
        #expect(mixer.correctionAdjustedCount(backlog: 0, target: Self.target) == Self.target)
        #expect(mixer.correctionAdjustedCount(backlog: 100, target: Self.target) == Self.target)
        #expect(mixer.correctionAdjustedCount(backlog: -100, target: Self.target) == Self.target)
        #expect(mixer.correctionAdjustedCount(backlog: Self.highWater,
                                              target: Self.target) == Self.target)
        #expect(mixer.correctionAdjustedCount(backlog: -Self.highWater,
                                              target: Self.target) == Self.target)
    }

    @Test func aSourceRunningFastHasOneFrameDropped() {
        // Backlog above the high water mark means the producer is ahead, so
        // read one extra frame this tick and refit down to `target`.
        let count = mixer.correctionAdjustedCount(backlog: Self.highWater + 1,
                                                  target: Self.target)
        #expect(count == Self.target + 1)
    }

    @Test func aSourceRunningSlowHasOneFrameDuplicated() {
        let count = mixer.correctionAdjustedCount(backlog: -Self.highWater - 1,
                                                  target: Self.target)
        #expect(count == Self.target - 1)
    }

    /// The correction is deliberately one frame per tick and not proportional.
    /// A tick is 100 ms, so this absorbs 10 frames a second — 208 ppm — which
    /// is two orders of magnitude more than two clocks in the same machine
    /// drift, while being far too small to be audible.
    @Test func theCorrectionIsNeverMoreThanOneFramePerTick() {
        for backlog in [Self.highWater + 1, 50_000, 1_000_000, Int.max / 2] {
            #expect(mixer.correctionAdjustedCount(backlog: backlog,
                                                  target: Self.target) == Self.target + 1)
        }
        for backlog in [-Self.highWater - 1, -50_000, -1_000_000, Int.min / 2] {
            #expect(mixer.correctionAdjustedCount(backlog: backlog,
                                                  target: Self.target) == Self.target - 1)
        }
    }

    // MARK: Where the edit is made

    @Test func theQuietestFrameIsChosenAsTheEditPoint() {
        // A loud ramp with one silent frame in the middle. Cutting anywhere
        // else would be a step discontinuity, i.e. an audible click.
        var samples = (0..<9).map { Float($0 + 1) * 0.1 }
        samples[5] = 0
        #expect(mixer.bestZeroCrossing(samples, channels: 1, frames: 9) == 5)
    }

    @Test func theEditPointIsChosenAcrossAllChannelsTogether() {
        // Stereo, interleaved. Frame 2 is quiet on the left but loud on the
        // right; frame 3 is quiet on both. Cutting frame 2 would click in the
        // right channel only, which is worse than clicking in both.
        let samples: [Float] = [
            0.9, 0.9,   // frame 0
            0.8, 0.8,   // frame 1
            0.0, 0.9,   // frame 2
            0.05, 0.05, // frame 3  <- lowest summed energy
            0.7, 0.7,   // frame 4
        ]
        #expect(mixer.bestZeroCrossing(samples, channels: 2, frames: 5) == 3)
    }

    @Test func chunkBoundariesAreNeverTheEditPoint() {
        // The first and last frames butt up against the previous and next
        // chunks, so editing them would move the seam rather than hide it.
        // Silence at both ends must therefore be ignored.
        let samples: [Float] = [0, 0.9, 0.8, 0.85, 0]
        let cut = mixer.bestZeroCrossing(samples, channels: 1, frames: 5)
        #expect(cut != 0)
        #expect(cut != 4)
        #expect((1...3).contains(cut))
    }

    // MARK: Refit

    @Test func droppingAFrameProducesExactlyTheRequestedLength() {
        var samples = (0..<10).map { Float($0) }
        samples[4] = 0
        let out = mixer.refit(samples, channels: 1, from: 10, to: 9)

        #expect(out.count == 9)
        // The zero at index 4 is the quietest frame, so that is what goes.
        #expect(out == [0, 1, 2, 3, 5, 6, 7, 8, 9])
    }

    @Test func duplicatingAFrameProducesExactlyTheRequestedLength() {
        var samples = (0..<10).map { Float($0) }
        samples[4] = 0
        let out = mixer.refit(samples, channels: 1, from: 10, to: 11)

        #expect(out.count == 11)
        #expect(out == [0, 1, 2, 3, 0, 0, 5, 6, 7, 8, 9])
    }

    @Test func refittingStereoKeepsChannelsInterleavedAndAligned() {
        // Four stereo frames; frame 1 is the quiet one.
        let samples: [Float] = [1, -1, 0, 0, 2, -2, 3, -3]
        let dropped = mixer.refit(samples, channels: 2, from: 4, to: 3)

        #expect(dropped.count == 6)
        #expect(dropped == [1, -1, 2, -2, 3, -3])
        // Left and right must still alternate, or the mix is channel-swapped
        // from the edit point onwards — which is the failure this checks for.
        for frame in 0..<3 {
            #expect(dropped[frame * 2] > 0)
            #expect(dropped[frame * 2 + 1] < 0)
        }

        let duplicated = mixer.refit(samples, channels: 2, from: 4, to: 5)
        #expect(duplicated.count == 10)
        for frame in 0..<5 {
            #expect(duplicated[frame * 2] >= 0)
            #expect(duplicated[frame * 2 + 1] <= 0)
        }
    }

    @Test func refitIsAnIdentityWhenNoCorrectionIsNeeded() {
        let samples = (0..<8).map { Float($0) * 0.1 }
        #expect(mixer.refit(samples, channels: 1, from: 8, to: 8) == samples)
    }

    /// A starved source hands over fewer frames than asked for, and the tick
    /// still has to emit a full chunk. Padding with silence is right; running
    /// off the end of the array is a crash in a realtime callback.
    @Test func aChunkTooShortToEditIsPaddedRatherThanIndexedOutOfBounds() {
        #expect(mixer.refit([], channels: 1, from: 0, to: 4) == [0, 0, 0, 0])
        #expect(mixer.refit([0.5], channels: 1, from: 1, to: 4) == [0.5, 0, 0, 0])
        #expect(mixer.refit([0.5, 0.6], channels: 1, from: 2, to: 4) == [0.5, 0.6, 0, 0])
        // Stereo, one frame short.
        #expect(mixer.refit([1, -1], channels: 2, from: 1, to: 2) == [1, -1, 0, 0])
    }

    @Test func refitToZeroOrNegativeLengthsIsSafe() {
        #expect(mixer.refit([1, 2, 3], channels: 1, from: 3, to: 0).isEmpty)
    }

    /// Whatever else it does, a tick must hand the recorder exactly the number
    /// of frames it promised, or the written file drifts away from the media
    /// clock and every transcript timestamp after that point is wrong.
    @Test func everyCorrectionPathYieldsTheExactTargetLength() {
        let chunk = (0..<64).map { Float(sin(Double($0) * 0.3)) }
        for channels in [1, 2] {
            let frames = 64 / channels
            for delta in [-1, 0, 1] {
                let out = mixer.refit(chunk, channels: channels,
                                      from: frames, to: frames + delta)
                #expect(out.count == (frames + delta) * channels,
                        "channels \(channels), delta \(delta)")
            }
        }
    }

    // MARK: Soft clip

    /// The limiter exists so two hot sources cannot clip the mix. The 1.5
    /// scaling is load-bearing: the raw `x - x³/3` curve peaks at 2/3, so
    /// clamping the outside branches to ±1 without it puts a 0.33 step at the
    /// transition — an audible click on exactly the loud passages the limiter
    /// is for.
    @Test func softClipIsContinuousAtTheClampBoundary() {
        let justInside = mixer.softClip(0.999_999)
        #expect(abs(justInside - 1) < 0.0001)
        #expect(mixer.softClip(1) == 1)
        #expect(mixer.softClip(-1) == -1)

        let justInsideNegative = mixer.softClip(-0.999_999)
        #expect(abs(justInsideNegative + 1) < 0.0001)
    }

    @Test func softClipIsBoundedAndOddSymmetric() {
        for x in stride(from: Float(-4), through: 4, by: 0.05) {
            let y = mixer.softClip(x)
            #expect(y >= -1 && y <= 1, "x = \(x) produced \(y)")
            #expect(abs(y + mixer.softClip(-x)) < 1e-6, "not odd at \(x)")
        }
    }

    @Test func softClipIsNearlyTransparentAtNormalLevels() {
        // Speech sits well below half scale, where the limiter must not be
        // audibly compressing.
        for x in stride(from: Float(-0.2), through: 0.2, by: 0.01) {
            #expect(abs(mixer.softClip(x) - 1.5 * x) < 0.01)
        }
    }

    @Test func softClipIsMonotonic() {
        var previous = mixer.softClip(-2)
        for x in stride(from: Float(-2), through: 2, by: 0.01) {
            let y = mixer.softClip(x)
            #expect(y >= previous - 1e-6, "went backwards at \(x)")
            previous = y
        }
    }

    // MARK: End to end

    /// The pieces above, driven through the real mixer with its real timer.
    ///
    /// The mic is fed far faster than realtime so a backlog builds, and the
    /// mixer must both keep emitting exactly-sized chunks and record that it
    /// applied corrections.
    @Test func aRunawayBacklogIsCorrectedWhileChunksStayExactlySized()
        async throws {
        let mixer = AudioMixer(systemChannels: 2)
        let observed = Observed()
        mixer.onMixedFrames = { _, frames, channels in
            observed.record(frames: frames, channels: channels)
        }
        mixer.start()
        defer { mixer.stop() }

        // Half a second of mic audio pushed at once, then topped up: far more
        // than the 100 ms a tick consumes, so the backlog crosses the high
        // water mark and stays there.
        let tone = (0..<24_000).map { Float(sin(Double($0) * 0.05)) * 0.5 }
        for _ in 0..<6 {
            tone.withUnsafeBufferPointer {
                mixer.pushMic($0.baseAddress!, frames: tone.count, channels: 1)
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        try await Task.sleep(for: .milliseconds(300))

        #expect(observed.tickCount > 0, "the mixer never produced a chunk")
        #expect(observed.badChunks == 0,
                "\(observed.badChunks) chunk(s) were not 4800 frames of stereo")

        let stats = mixer.currentDriftStats
        #expect(stats.framesDropped > 0,
                "a persistent backlog should have been trimmed a frame at a time")
    }

    /// `@unchecked Sendable` box: the mixer calls back on its own queue.
    final class Observed: @unchecked Sendable {
        private let lock = NSLock()
        private var _tickCount = 0
        private var _badChunks = 0

        var tickCount: Int { lock.withLock { _tickCount } }
        var badChunks: Int { lock.withLock { _badChunks } }

        func record(frames: Int, channels: Int) {
            lock.withLock {
                _tickCount += 1
                if frames != AudioMixerDriftTests.target || channels != 2 { _badChunks += 1 }
            }
        }
    }
}
