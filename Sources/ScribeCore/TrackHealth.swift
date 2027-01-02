import Foundation

/// Whether both sides of a call are being heard.
///
/// In ten of a hundred real recordings the microphone had written down nothing, or next to
/// nothing, and nobody knew until the meeting was over. A dead track has no sound at all, not even that of a room, and that can be
/// seen while there is still time to change the headset.
///
/// It only reads levels that are there anyway. It cannot stop anything.
public struct TrackHealth: Sendable, Equatable {
    public enum Notice: String, Sendable, Codable, CaseIterable {
        case cannotHearYou, cannotHearOthers
        /// Only a microphone, and it gives no sound whatever.
        case hearsNothing

        public var title: String {
            switch self {
            case .cannotHearYou: "Scribe cannot hear you"
            case .cannotHearOthers: "Scribe cannot hear the others"
            case .hearsNothing: "Scribe hears nothing at all"
            }
        }
        public var advice: String {
            switch self {
            case .cannotHearYou: "Your microphone has been completely silent while the others talked. Check that your headset is not muted, and which microphone is chosen."
            case .cannotHearOthers: "You have been talking, and no sound has come from the call. Check that the call plays through this Mac, and that Scribe may record its sound."
            case .hearsNothing: "The microphone gives no sound, not even that of the room. Check that a headset is not muted and that no other app is using the microphone."
            }
        }
    }

    /// What is wrong now, if anything.
    public private(set) var current: Notice?

    /// Less than this is no sound at all. The quietest room is above it.
    private static let dead: Float = 0.00003
    private static let speech: Float = 0.012
    /// How much the other side has to have said before silence means anything.
    private static let talk: TimeInterval = 8
    private static let soon: TimeInterval = 20
    /// With nobody else to compare with.
    private static let alone: TimeInterval = 30
    /// A call in which somebody was heard before is given five minutes: people give talks.
    private static let later: TimeInterval = 300

    private struct Side: Equatable { var silentSince: TimeInterval?, spokenSinceOtherFellSilent: TimeInterval = 0, wasHeard = false }
    private var you = Side(), others = Side()
    private var told: Set<Notice> = []
    private var last: TimeInterval?
    private let expectsOthers: Bool

    public init(expectsOthers: Bool) { self.expectsOthers = expectsOthers }

    /// - Parameters: the level of each side, from 0 to 1, and the moment.
    /// - Returns: something to say, once for each thing that can be wrong.
    public mutating func take(you near: Float, others far: Float, isMuted: Bool, at now: TimeInterval) -> Notice? {
        let passed = min(1, max(0, now - (last ?? now)))
        last = now
        func follow(_ side: inout Side, _ level: Float, _ other: Float, isOff: Bool) {
            if level > Self.dead || isOff {
                side.silentSince = nil
                side.spokenSinceOtherFellSilent = 0
                if level > Self.dead { side.wasHeard = true }
            } else {
                side.silentSince = side.silentSince ?? now
                if other > Self.speech { side.spokenSinceOtherFellSilent += passed }
            }
        }
        follow(&you, near, far, isOff: isMuted)
        follow(&others, far, near, isOff: !expectsOthers)

        if current == .cannotHearYou || current == .hearsNothing, you.silentSince == nil { current = nil }
        if current == .cannotHearOthers, others.silentSince == nil { current = nil }
        for (side, notice, wait) in [(you, Notice.cannotHearYou, Self.soon), (others, .cannotHearOthers, others.wasHeard ? Self.later : Self.soon)] {
            guard let since = side.silentSince, now - since >= wait, side.spokenSinceOtherFellSilent >= Self.talk, told.insert(notice).inserted else { continue }
            current = notice
            return notice
        }
        if !expectsOthers, let since = you.silentSince, now - since >= Self.alone, told.insert(.hearsNothing).inserted {
            current = .hearsNothing
            return .hearsNothing
        }
        return nil
    }
}
