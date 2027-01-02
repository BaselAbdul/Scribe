import Foundation
import ScribeCore
import Testing

@Suite("The wave in the menu bar")
struct SoundStripTests {
    @Test("It always has the same length, and the newest sound is the last")
    func length() {
        var strip = SoundStrip()
        #expect(strip.moments.count == SoundStrip.count)
        for i in 0..<100 { strip.add(you: Float(i) / 100, others: 0) }
        #expect(strip.moments.count == SoundStrip.count)
        #expect(strip.moments.last?.you == Float(0.99).squareRoot())
    }

    @Test("Each side is by itself, and nothing is above the top")
    func sides() {
        var strip = SoundStrip()
        strip.add(you: 7, others: 0.25)
        #expect(strip.moments.last == .init(you: 1, others: 0.5))
        strip.add(you: -1, others: .nan)
        #expect(strip.moments.last == .init(you: 0, others: 0))
    }

    @Test("Muted, your half is hollow and not merely quiet")
    func muted() {
        var strip = SoundStrip()
        strip.add(you: 0.9, others: 0.1, isMuted: true)
        #expect(strip.moments.last?.isMuted == true)
        #expect(strip.moments.last?.you == 0)
    }

    @Test("A mark travels with the moment it was set at")
    func marks() {
        var strip = SoundStrip()
        strip.add(you: 0.1, others: 0)
        strip.mark()
        #expect(strip.moments.last?.isMarked == true)
        for _ in 0..<5 { strip.add(you: 0.1, others: 0) }
        #expect(strip.moments.firstIndex { $0.isMarked } == SoundStrip.count - 6)
        for _ in 0..<SoundStrip.count { strip.add(you: 0.1, others: 0) }
        #expect(!strip.moments.contains { $0.isMarked })
    }

    @Test("It says for how long nobody has spoken")
    func quiet() {
        var strip = SoundStrip()
        for _ in 0..<50 { strip.add(you: 0.001, others: 0) }
        #expect(abs(strip.quiet - 50 * SoundStrip.step) < 0.001)
        strip.add(you: 0, others: 0.2)
        #expect(strip.quiet == 0)
        // Muted, your own voice does not count: nobody hears it.
        strip.add(you: 0.5, others: 0, isMuted: true)
        #expect(strip.quiet > 0)
    }

    @Test("The five bars of the icon follow the last half second")
    func bars() {
        var strip = SoundStrip()
        #expect(strip.bars == [0, 0, 0, 0, 0])
        for i in 1...5 { strip.add(you: Float(i * i) / 100, others: 0) }
        #expect(strip.bars.count == 5)
        #expect(strip.bars.max() == 0.5)
        #expect(zip(strip.bars, [0.1, 0.2, 0.3, 0.4, 0.5]).allSatisfy { abs($0 - $1) < 0.001 })
    }
}
