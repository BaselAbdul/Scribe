import Foundation
import Testing
@testable import ScribeCore

/// How late, and how loudly, the call is heard by the microphone.
@Suite("TrackAlignment")
struct TrackAlignmentTests {

    static let rate = 16_000.0

    /// Speech-shaped bursts: loud and quiet stretches of uneven length.
    static func bursts(seconds: Double, seed: UInt64, level: Float = 0.3) -> [Float] {
        var state = seed
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(UInt64(1) << 31)
        }
        var out: [Float] = []
        let total = Int(seconds * rate)
        out.reserveCapacity(total)
        while out.count < total {
            let length = Int((0.15 + random() * 0.6) * rate)
            let loud = random() > 0.45
            let gain = loud ? level * Float(0.3 + random() * 0.7) : 0.0005
            for _ in 0..<min(length, total - out.count) {
                out.append(gain * Float(random() * 2 - 1))
            }
        }
        return out
    }

    static func delayed(_ signal: [Float], by seconds: Double, gain: Float) -> [Float] {
        let shift = Int(seconds * rate)
        return signal.indices.map { $0 >= shift ? signal[$0 - shift] * gain : 0 }
    }

    @Test("A call heard 100 ms late and 12 dB down is found")
    func findsTheDelay() {
        let call = Self.bursts(seconds: 40, seed: 7)
        let microphone = Self.delayed(call, by: 0.1, gain: 0.25)
        let found = TrackAlignment.measure(microphone: microphone, call: call, sampleRate: Self.rate)
        #expect(abs(found.lag - 0.1) <= 0.02)
        #expect(found.leak > 0.5)
    }

    @Test("Two people talking over a clean line do not look like an echo")
    func unrelatedSpeechIsNotLeak() {
        let found = TrackAlignment.measure(microphone: Self.bursts(seconds: 40, seed: 11),
                                           call: Self.bursts(seconds: 40, seed: 23),
                                           sampleRate: Self.rate)
        #expect(found.leak < 0.3)
    }

    @Test("A microphone that was never unmuted has no leak")
    func silentMicrophone() {
        let call = Self.bursts(seconds: 20, seed: 7)
        let found = TrackAlignment.measure(microphone: Array(repeating: 0, count: call.count),
                                           call: call, sampleRate: Self.rate)
        #expect(found.leak == 0)
        #expect(found.lag == 0)
    }

    @Test("Too little audio to judge is no leak, not a crash", arguments: [0, 1, 4_000])
    func tooShort(count: Int) {
        let clip = Array(repeating: Float(0.1), count: count)
        #expect(TrackAlignment.measure(microphone: clip, call: clip, sampleRate: Self.rate).leak == 0)
    }

    @Test("Tracks of different lengths are compared where they overlap")
    func differentLengths() {
        let call = Self.bursts(seconds: 40, seed: 7)
        let microphone = Array(Self.delayed(call, by: 0.1, gain: 0.25).prefix(Int(30 * Self.rate)))
        #expect(TrackAlignment.measure(microphone: microphone, call: call,
                                       sampleRate: Self.rate).leak > 0.5)
    }
}
