import Foundation

/// How much of the call the microphone heard, and how late.
///
/// Without headphones the far side comes out of the speakers and back in through
/// the microphone, and every commitment they make is transcribed twice, once
/// under each person's name. Removing that echo needs two numbers: whether it is
/// there at all, and how far behind the call it runs. Measured on this user's
/// meetings the leak is either absent or loud, and nearly always 100 ms late.
///
/// It compares loudness over time rather than the waveforms themselves. A room
/// and a speaker change a waveform beyond recognition and leave the rhythm of
/// speech alone.
public enum TrackAlignment {

    /// Leak at or above this is worth removing.
    public static let audibleLeak = 0.3

    private static let hop: TimeInterval = 0.02
    private static let earliest = -25   // −500 ms
    private static let latest = 50      // +1000 ms
    /// Long enough to hold several turns by each side.
    private static let windowSeconds: TimeInterval = 90
    /// Loudness below this is treated as silence, so that the difference between
    /// two kinds of nothing is not mistaken for a pattern.
    private static let floorDecibels: Float = -70

    /// - Returns: `lag` in seconds, positive when the microphone is behind the
    ///   call, and `leak` from 0 to 1. Both are 0 when there is nothing to judge.
    public static func measure(microphone: [Float],
                               call: [Float],
                               sampleRate: Double) -> (lag: TimeInterval, leak: Double) {
        let near = loudness(microphone, sampleRate: sampleRate)
        let far = loudness(call, sampleRate: sampleRate)
        let count = min(near.count, far.count)
        // Anything shorter than the search itself always finds some alignment.
        guard count >= 3 * (latest - earliest) else { return (0, 0) }

        // Three places rather than one, because any single minute may be one
        // person talking. The median survives one bad window.
        let length = min(count, Int(windowSeconds / hop))
        let found = [0.0, 0.5, 1.0].map { place -> (lag: Int, score: Double) in
            let start = Int(Double(count - length) * place)
            return bestLag(near[start..<start + length], far[start..<start + length])
        }.sorted { $0.score < $1.score }
        let middle = found[1]
        guard middle.score > 0 else { return (0, 0) }
        return (Double(middle.lag) * hop, middle.score)
    }

    private static func bestLag(_ near: ArraySlice<Float>,
                                _ far: ArraySlice<Float>) -> (lag: Int, score: Double) {
        var best = (lag: 0, score: 0.0)
        for lag in earliest...latest {
            let score = lag >= 0
                ? correlation(near.dropFirst(lag), far.dropLast(lag))
                : correlation(near.dropLast(-lag), far.dropFirst(-lag))
            if score > best.score { best = (lag, score) }
        }
        return best
    }

    /// Loudness in decibels, one value per hop.
    private static func loudness(_ samples: [Float], sampleRate: Double) -> [Float] {
        let size = Int(sampleRate * hop)
        guard size > 0, samples.count >= size else { return [] }
        return samples.withUnsafeBufferPointer { buffer in
            (0..<samples.count / size).map { index in
                var energy: Float = 0
                for offset in index * size..<(index + 1) * size {
                    energy += buffer[offset] * buffer[offset]
                }
                return max(floorDecibels, 10 * log10(max(energy / Float(size), 1e-12)))
            }
        }
    }

    private static func correlation(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> Double {
        let count = Double(min(a.count, b.count))
        guard count > 1 else { return 0 }
        var sumA = 0.0, sumB = 0.0, squareA = 0.0, squareB = 0.0, product = 0.0
        for (x, y) in zip(a, b) {
            let x = Double(x), y = Double(y)
            sumA += x; sumB += y
            squareA += x * x; squareB += y * y; product += x * y
        }
        let spread = (squareA - sumA * sumA / count) * (squareB - sumB * sumB / count)
        // A flat line has no rhythm to share.
        guard spread > 1e-6 else { return 0 }
        return (product - sumA * sumB / count) / spread.squareRoot()
    }
}
