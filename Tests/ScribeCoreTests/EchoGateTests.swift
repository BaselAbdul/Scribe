import Foundation
import Testing
@testable import ScribeCore

/// Speech-like loudness: syllables of an uneven length and height, with pauses between phrases.
private struct Talk {
    var state: UInt64
    mutating func dice() -> Float { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Float(state >> 40) / Float(1 << 24) }
    mutating func say(_ seconds: Double, level: Float) -> [Float] {
        var out: [Float] = []; let count = Int(seconds * 48_000); var phase: Float = 0
        while out.count < count {
            let syllable = Int((0.08 + 0.2 * dice()) * 48_000), height = level * (0.25 + 0.75 * dice()), pitch = 110 + 180 * dice(), isPause = dice() < 0.18
            for i in 0..<syllable { phase += 2 * .pi * pitch / 48_000; out.append(isPause ? 0 : height * sin(phase) * sin(.pi * Float(i) / Float(syllable))) }
        }
        return Array(out.prefix(count))
    }
    mutating func nobody(_ seconds: Double) -> [Float] { (0..<Int(seconds * 48_000)).map { _ in 0 } }
    mutating func noise(_ x: [Float], _ level: Float) -> [Float] { x.map { $0 + level * (dice() * 2 - 1) } }
}

private func echo(of call: [Float], gain: Float, late: Double) -> [Float] {
    var out = [Float](repeating: 0, count: call.count)
    for (more, part) in [(0.0, Float(1)), (0.012, 0.4), (0.03, 0.3), (0.07, 0.2), (0.14, 0.1)] { let d = Int((late + more) * 48_000); for i in d..<call.count { out[i] += gain * part * call[i - d] } }
    return out
}

/// What the gate lets through, in tenths of a second as the mixer gives them to it.
private func run(_ gate: inout EchoGate, _ microphone: [Float], _ call: [Float]) -> [Float] {
    stride(from: 0, to: microphone.count - 4799, by: 4800).flatMap { at in
        gate.gains(microphone: Array(microphone[at..<at + 4800]), call: Array(call[at..<at + 4800]))
    }
}
private func mean(_ gains: [Float], _ from: Double, _ to: Double) -> Float { let part = gains[Int(from / 0.02)..<Int(to / 0.02)]; return part.reduce(0, +) / Float(part.count) }

/// How much of the sound comes through, which is not the same: in a pause there is nothing to keep out.
private func passed(_ gains: [Float], _ sound: [Float], _ from: Double, _ to: Double) -> Float {
    var all: Float = 0, through: Float = 0
    for i in Int(from * 48_000)..<Int(to * 48_000) { let e = sound[i] * sound[i], g = gains[min(gains.count - 1, i / 960)]; all += e; through += g * g * e }
    return through / all
}

@Suite struct EchoGateTests {

    @Test func withHeadphonesNothingIsEverTurnedDown() {
        var a = Talk(state: 1), b = Talk(state: 2), gate = EchoGate()
        let near = a.noise(a.say(20, level: 0.2) + a.nobody(20) + a.say(20, level: 0.2), 0.002), far = b.say(60, level: 0.3)
        #expect(run(&gate, near, far).allSatisfy { $0 == 1 })
        #expect(!gate.hearsTheCall)
    }

    @Test func theCallComingBackIsTurnedDown() {
        var a = Talk(state: 3), b = Talk(state: 4), gate = EchoGate()
        let far = b.say(40, level: 0.3), near = a.noise(echo(of: far, gain: 0.6, late: 0.1), 0.002)
        let gains = run(&gate, near, far)
        #expect(gate.hearsTheCall)
        #expect(passed(gains, near, 15, 40) < 0.1)
    }

    @Test func yourWordsAreKeptWhileTheCallIsQuiet() {
        var a = Talk(state: 5), b = Talk(state: 6), gate = EchoGate()
        let far = b.say(25, level: 0.3) + b.nobody(10) + b.say(5, level: 0.3)
        let you = a.nobody(26) + a.say(8, level: 0.15) + a.nobody(6)
        let near = a.noise(zip(echo(of: far, gain: 0.6, late: 0.1), you).map { $0 + $1 }, 0.002)
        let gains = run(&gate, near, far)
        #expect(passed(gains, near, 12, 24) < 0.1)
        #expect(mean(gains, 26, 34) > 0.98)
    }

    @Test func talkingOverTheCallIsHeard() {
        var a = Talk(state: 7), b = Talk(state: 8), gate = EchoGate()
        let far = b.say(40, level: 0.2), you = a.nobody(25) + a.say(8, level: 0.6) + a.nobody(7)
        let near = a.noise(zip(echo(of: far, gain: 0.35, late: 0.16), you).map { $0 + $1 }, 0.002)
        let gains = run(&gate, near, far)
        #expect(mean(gains, 25.2, 33) > 0.8)
        #expect(passed(gains, near, 35, 40) < 0.1)
    }

    @Test func putOnHeadphonesInTheMiddleItOpensAgain() {
        var a = Talk(state: 9), b = Talk(state: 10), gate = EchoGate()
        let far = b.say(90, level: 0.3); var near = echo(of: far, gain: 0.6, late: 0.1)
        for i in 30 * 48_000..<near.count { near[i] = 0 }
        let you = a.nobody(60) + a.say(30, level: 0.1); near = a.noise(zip(near, you).map { $0 + $1 }, 0.002)
        let gains = run(&gate, near, far)
        #expect(!gate.hearsTheCall)
        #expect(mean(gains, 75, 90) == 1)
    }
}
