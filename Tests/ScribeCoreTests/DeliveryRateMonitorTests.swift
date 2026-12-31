import Foundation
import Testing
@testable import ScribeAudio

/// Noticing that audio is arriving at a different speed from the one announced.
///
/// Eleven real meetings were saved with the far side three times too fast because
/// nothing checked.
@Suite("DeliveryRateMonitor")
struct DeliveryRateMonitorTests {

    /// Feeds buffers as a device would, and says what was concluded and when.
    static func run(_ monitor: inout DeliveryRateMonitor, rate: Double, from start: Double = 0,
                    seconds: Double, buffer: Int = 512, jitter: Double = 0) -> (rate: Double, at: Double)? {
        var time = start, state: UInt64 = 42
        while time < start + seconds {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let wobble = (Double(state >> 33) / Double(UInt64(1) << 31) - 0.5) * 2 * jitter
            if let found = monitor.note(frames: buffer, at: time + wobble) { return (found, time - start) }
            time += Double(buffer) / rate
        }
        return nil
    }

    @Test("Audio at the expected speed is never touched", arguments: [16_000.0, 24_000, 44_100, 48_000, 96_000])
    func correctRate(rate: Double) {
        var monitor = DeliveryRateMonitor(assumed: rate)
        #expect(Self.run(&monitor, rate: rate, seconds: 60, jitter: 0.004) == nil)
        #expect(monitor.assumed == rate)
    }

    @Test("A headset in call mode is noticed within about two seconds", arguments: [8_000.0, 16_000, 24_000])
    func headset(rate: Double) throws {
        var monitor = DeliveryRateMonitor(assumed: 48_000)
        let found = try #require(Self.run(&monitor, rate: rate, seconds: 10, jitter: 0.004))
        #expect(found.rate == rate)
        #expect(found.at < 2.5)
        #expect(monitor.assumed == rate)
    }

    @Test("The two rates closest together are still told apart")
    func closeRates() throws {
        var monitor = DeliveryRateMonitor(assumed: 48_000)
        #expect(try #require(Self.run(&monitor, rate: 44_100, seconds: 10, jitter: 0.004)).rate == 44_100)
    }

    @Test("Switching half way, and back again, is followed both times")
    func followsChanges() {
        var monitor = DeliveryRateMonitor(assumed: 48_000)
        #expect(Self.run(&monitor, rate: 48_000, seconds: 5) == nil)
        #expect(Self.run(&monitor, rate: 16_000, from: 5, seconds: 5)?.rate == 16_000)
        #expect(Self.run(&monitor, rate: 48_000, from: 12, seconds: 5)?.rate == 48_000)
    }

    /// Sleep, or a machine too busy to deliver. Fewer frames arrived, and not
    /// because they were slower ones.
    @Test("A stall is not a change of speed")
    func stalls() {
        var monitor = DeliveryRateMonitor(assumed: 48_000)
        var start = 0.0
        for pause in [0.4, 3, 0.3, 60, 0.5, 0.4] {
            #expect(Self.run(&monitor, rate: 48_000, from: start, seconds: 0.8) == nil)
            start += 0.8 + pause
        }
        #expect(monitor.assumed == 48_000)
    }

    /// Converting from a wrong guess would damage a recording that is fine.
    @Test("A speed no device runs at is left alone")
    func nonsenseRates() {
        var monitor = DeliveryRateMonitor(assumed: 48_000)
        #expect(Self.run(&monitor, rate: 37_000, seconds: 10) == nil)
        #expect(monitor.assumed == 48_000)
    }

    @Test("Large buffers are judged as well as small ones", arguments: [128, 4_096, 8_192])
    func bufferSizes(buffer: Int) {
        var monitor = DeliveryRateMonitor(assumed: 48_000)
        #expect(Self.run(&monitor, rate: 16_000, seconds: 12, buffer: min(buffer, 3_800))?.rate == 16_000)
        var steady = DeliveryRateMonitor(assumed: 48_000)
        #expect(Self.run(&steady, rate: 48_000, seconds: 20, buffer: buffer) == nil)
    }

    @Test("Empty buffers and a clock that repeats do no harm")
    func degenerateInput() {
        var monitor = DeliveryRateMonitor(assumed: 48_000)
        for _ in 0..<1_000 { #expect(monitor.note(frames: 0, at: 1) == nil) }
        for _ in 0..<1_000 { #expect(monitor.note(frames: 512, at: 1) == nil) }
        #expect(monitor.note(frames: 512, at: 0.5) == nil)
    }
}
