#if os(macOS)
import Foundation
import Testing
@testable import ScribeAudio

/// A headset going in and out of call mode, without the headset.
///
/// The same code the recorder uses, fed the way Core Audio feeds it: buffers of
/// samples with a time on each. What matters is what gets written down, so these
/// check the pitch and the length of what comes out.
@Suite("CallAudioResampler")
struct CallAudioResamplerTests {

    /// Plays a tone through the recorder's code. `rates` is what the device is
    /// really doing, and nobody tells the recorder when it changes.
    static func record(_ rates: [(rate: Double, seconds: Double)], startingAt assumed: Double,
                       tone: Double = 440, channels: Int = 2) throws -> [Float] {
        let resampler = try CallAudioResampler(rate: assumed, channels: channels)
        var written: [Float] = []
        var clock = 100.0, phase = 0.0
        for (rate, seconds) in rates {
            let end = clock + seconds
            while clock < end {
                let frames = 512
                var buffer = [Float](repeating: 0, count: frames * channels)
                for frame in 0..<frames {
                    phase += 2 * .pi * tone / rate
                    for channel in 0..<channels { buffer[frame * channels + channel] = Float(sin(phase)) * 0.5 }
                }
                buffer.withUnsafeBufferPointer {
                    resampler.process($0.baseAddress!, frames: frames, at: clock) { samples, count in
                        for frame in 0..<count { written.append(samples[frame * channels]) }
                    }
                }
                clock += Double(frames) / rate
            }
        }
        return written
    }

    /// Pitch of a stretch of 48 kHz audio, by counting upward zero crossings.
    static func pitch(_ samples: [Float], from: Double, to: Double) -> Double {
        let first = Int(from * 48_000), last = min(samples.count, Int(to * 48_000))
        // Too short to hold this stretch, which is what the fault looks like.
        guard first >= 0, first < last else { return 0 }
        let part = samples[first..<last]
        let crossings = zip(part, part.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        return Double(crossings) / (Double(part.count) / 48_000)
    }

    @Test("A headset that drops to call quality is recorded at the right pitch and length", arguments: [
        8_000.0, 16_000, 24_000,
    ])
    func headsetEntersCallMode(rate: Double) throws {
        let written = try Self.record([(48_000, 5), (rate, 20)], startingAt: 48_000)
        #expect(abs(Self.pitch(written, from: 1, to: 4) - 440) < 5)
        // Everything after the couple of seconds it takes to notice.
        let end = Double(written.count) / 48_000
        #expect(abs(Self.pitch(written, from: end - 15, to: end - 1) - 440) < 5)
        // The old recorder wrote these 20 seconds as 7.
        #expect(end > 25 - 2.5 && end < 25.5)
    }

    @Test("And back again when the call ends")
    func headsetLeavesCallMode() throws {
        let written = try Self.record([(48_000, 4), (16_000, 12), (48_000, 12)], startingAt: 48_000)
        let end = Double(written.count) / 48_000
        #expect(abs(Self.pitch(written, from: end - 8, to: end - 1) - 440) < 5)
        #expect(abs(end - 28) < 5)
    }

    @Test("A headset already in call mode is right from the first sample")
    func alreadyInCallMode() throws {
        let written = try Self.record([(16_000, 10)], startingAt: 16_000)
        #expect(abs(Self.pitch(written, from: 0.2, to: 9.5) - 440) < 3)
        #expect(abs(Double(written.count) / 48_000 - 10) < 0.1)
    }

    @Test("An ordinary recording passes through untouched")
    func ordinaryRecording() throws {
        let written = try Self.record([(48_000, 10)], startingAt: 48_000)
        #expect(abs(Double(written.count) / 48_000 - 10) < 0.02)
        #expect(abs(written.map(abs).max()! - 0.5) < 0.001)
    }

    @Test("One channel works as well as two")
    func mono() throws {
        let written = try Self.record([(16_000, 6)], startingAt: 16_000, channels: 1)
        #expect(abs(Self.pitch(written, from: 0.2, to: 5.5) - 440) < 3)
    }
}
#endif
