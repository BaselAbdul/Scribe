import Foundation

/// How loud both sides were in the last four seconds, for the wave in the menu bar.
///
/// A copy of levels that are there anyway. It holds no sound, and nothing waits for it.
public struct SoundStrip: Sendable, Equatable {
    public struct Moment: Sendable, Equatable {
        public var you: Float, others: Float
        /// Your voice was left out on purpose, which is not the same as being quiet.
        public var isMuted: Bool, isMarked: Bool

        public init(you: Float = 0, others: Float = 0, isMuted: Bool = false, isMarked: Bool = false) { self.you = you; self.others = others; self.isMuted = isMuted; self.isMarked = isMarked }
    }

    public static let count = 44
    /// Seconds from one bar to the next.
    public static let step = 0.095
    /// Quieter than this is a room in which nobody speaks.
    private static let voice: Float = 0.17

    /// The newest is the last.
    public private(set) var moments = [Moment](repeating: Moment(), count: count)
    /// Seconds since somebody was heard.
    public private(set) var quiet: TimeInterval = 0

    public init() {}

    /// - Parameters: how loud each side is, from 0 to 1.
    public mutating func add(you: Float, others: Float, isMuted: Bool = false) {
        // The root, because that is closer to how loud it sounds.
        func height(_ level: Float) -> Float { level > 0 ? min(1, level).squareRoot() : 0 }
        let new = Moment(you: isMuted ? 0 : height(you), others: height(others), isMuted: isMuted)
        moments.removeFirst()
        moments.append(new)
        quiet = max(new.you, new.others) > Self.voice ? 0 : quiet + Self.step
    }

    public mutating func mark() { moments[moments.count - 1].isMarked = true }

    /// For the icon: the last five, the louder side of each.
    public var bars: [Float] { moments.suffix(5).map { max($0.you, $0.others) } }
}
