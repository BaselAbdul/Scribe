import Foundation

/// Turns the microphone down, for live listening only, while it hears nothing but the call.
///
/// Without headphones the others come out of the loudspeakers and back in through the microphone.
/// In the mix each sentence of theirs is then there twice, a tenth of a second apart, and the
/// recogniser makes two to three times as many mistakes. The careful listening afterwards takes
/// the echo out of the sound itself. That needs the whole recording and a second model, so during
/// a meeting this much simpler thing has to do: it knows how loud the echo of the call must be at
/// each moment, and lets the microphone through only when there is more than that.
///
/// It compares loudness, like `TrackAlignment`, and changes nothing until it has measured that the
/// microphone hears the call. With headphones it never does. What is recorded does not pass through
/// here at all.
public struct EchoGate: Sendable {
    /// Seconds for which one answer holds.
    public static let hop = 0.02

    private static let samples = Int(48_000 * hop)
    private static let memory = Int(40 / hop)
    /// An echo later than this is somebody else speaking.
    private static let latest = Int(0.6 / hop), earliest = -Int(0.16 / hop)
    private static let silence: Float = -70
    /// How fast a room forgets, for each step.
    private static let fading: Float = 1.2
    private static let tail = 20
    /// Louder than the echo can be, by this much: somebody speaks.
    private static let clearly: Float = 6
    private static let closed: Float = 0.05

    private var near: [Float] = [], far: [Float] = []
    private var sinceLearning = 0, lag = 0
    private var echo: Float = 0
    private var hold = 0
    public private(set) var hearsTheCall = false

    public init() {}

    /// - Returns: for each fiftieth of a second, how much of the microphone to let through.
    public mutating func gains(microphone: [Float], call: [Float]) -> [Float] {
        let count = min(microphone.count, call.count) / Self.samples
        guard count > 0 else { return [] }
        for i in 0..<count {
            near.append(Self.loudness(microphone, i)); far.append(Self.loudness(call, i))
        }
        if near.count > Self.memory + 50 { near.removeFirst(near.count - Self.memory); far.removeFirst(far.count - Self.memory) }
        sinceLearning += count
        if sinceLearning >= Int(2 / Self.hop), near.count >= Int(8 / Self.hop) { sinceLearning = 0; learn() }
        guard hearsTheCall else { return [Float](repeating: 1, count: count) }

        let first = near.count - count
        // How far above the echo each moment is. One loud moment alone is the echo being uneven,
        // so it is the middle of five that counts.
        let above = (max(0, first - 2)..<near.count).map { near[$0] - expected(at: $0) }
        return (0..<count).map { i in
            let at = i + first - max(0, first - 2)
            let around = above[max(0, at - 2)...min(above.count - 1, at + 2)].sorted()
            if around[around.count / 2] > Self.clearly { hold = Int(0.2 / Self.hop) } else { hold -= 1 }
            return hold > 0 ? 1 : Self.closed
        }
    }

    /// The echo of the call at this moment.
    private func expected(at index: Int) -> Float { heard(at: index) + echo }

    /// The loudest thing of the call that can still be in the room.
    private func heard(at index: Int) -> Float {
        var loudest = Self.silence
        for k in -2...Self.tail {
            let then = index - lag - k
            guard far.indices.contains(then) else { continue }
            loudest = max(loudest, far[then] - Self.fading * Float(max(0, k)))
        }
        return loudest
    }

    private mutating func learn() {
        // Only the moments in which the call is not silent can say anything.
        guard far.reduce(0, { $0 + ($1 > -50 ? 1 : 0) }) >= Int(4 / Self.hop) else { return }
        var best = (lag: 0, score: 0.0)
        for lag in Self.earliest...Self.latest {
            let score = lag >= 0 ? Self.likeness(near.dropFirst(lag), far.dropLast(lag)) : Self.likeness(near.dropLast(-lag), far.dropFirst(-lag))
            if score > best.score { best = (lag, score) }
        }
        // Twice the same question with two answers, so that it does not waver.
        hearsTheCall = best.score >= (hearsTheCall ? 0.25 : TrackAlignment.audibleLeak + 0.1)
        guard hearsTheCall else { return }
        lag = best.lag
        // How strong the echo is can only be seen while the call itself is the loudest thing in
        // the room, and not in what is left of it a moment later.
        let louder = near.indices.compactMap { i -> Float? in
            guard far.indices.contains(i - lag) else { return nil }
            let now = far[i - lag]
            return now > -50 && now >= heard(at: i) - 1 ? near[i] - now : nil
        }.sorted()
        if !louder.isEmpty { echo = louder[louder.count / 2] }
    }

    private static func loudness(_ x: [Float], _ i: Int) -> Float {
        var energy: Float = 0
        for at in i * samples..<(i + 1) * samples { energy += x[at] * x[at] }
        return max(silence, 10 * log10(max(energy / Float(samples), 1e-12)))
    }

    private static func likeness(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> Double {
        let n = Float(min(a.count, b.count)); guard n > 1 else { return 0 }
        let meanA = a.reduce(0, +) / n, meanB = b.reduce(0, +) / n
        var ab: Float = 0, aa: Float = 0, bb: Float = 0
        for (x, y) in zip(a, b) { let p = x - meanA, q = y - meanB; ab += p * q; aa += p * p; bb += q * q }
        return aa > 0 && bb > 0 ? Double(ab / (aa * bb).squareRoot()) : 0
    }
}
