import Foundation

/// Measures how fast audio is really arriving, and says when it is not the rate
/// everybody assumed.
///
/// A Bluetooth headset drops from 48 kHz to 16 kHz when something opens its
/// microphone, which in a meeting is always. Scribe read the rate once when
/// capture began, went on treating 16 kHz sound as 48 kHz, and wrote the far side
/// of eleven meetings three times too fast. There are properties that announce
/// such a change and Scribe now listens to them, but this does not depend on
/// being told: frames divided by seconds is the rate.
///
/// It is slow to act on purpose. Converting from a rate that is wrong would damage
/// a recording that was fine, so it wants two windows in a row to agree on a rate
/// some device really runs at, and it throws a window away if delivery paused
/// inside it.
struct DeliveryRateMonitor {

    /// What the audio is currently being treated as.
    private(set) var assumed: Double

    private static let deviceRates: [Double] = [
        8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000,
    ]
    private static let window: TimeInterval = 1
    /// A gap longer than this is a pause in delivery, not a slower device.
    private static let stall: TimeInterval = 0.25
    /// 44.1 and 48 kHz are 8% apart, so this cannot confuse them.
    private static let tolerance = 0.03

    private var windowStart: TimeInterval?
    private var last: TimeInterval = 0
    private var frames = 0
    private var suspect: Double?

    init(assumed: Double) {
        self.assumed = assumed
    }

    /// Records one buffer.
    ///
    /// - Parameter time: when it arrived, on any clock that runs in real seconds.
    /// - Returns: the real rate, once, when it turns out to be a different one.
    mutating func note(frames count: Int, at time: TimeInterval) -> Double? {
        guard let start = windowStart, time >= last, time - last < Self.stall else {
            begin(with: count, at: time)
            suspect = nil
            return nil
        }
        last = time
        let elapsed = time - start
        guard elapsed >= Self.window else {
            frames += count
            return nil
        }
        // The frames counted are those that arrived from the start of the window
        // up to this buffer. This one belongs to the next.
        let measured = Double(frames) / elapsed
        begin(with: count, at: time)

        guard abs(measured / assumed - 1) > Self.tolerance,
              let rate = Self.deviceRates.first(where: { abs(measured / $0 - 1) <= Self.tolerance }) else {
            suspect = nil
            return nil
        }
        guard suspect == rate else {
            suspect = rate
            return nil
        }
        suspect = nil
        assumed = rate
        return rate
    }

    private mutating func begin(with count: Int, at time: TimeInterval) {
        windowStart = time
        last = time
        frames = count
    }
}
