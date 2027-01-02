import Foundation
import Testing
@testable import ScribeCore

/// Is each side being heard? Told once, when it can still be put right.
@Suite("TrackHealth")
struct TrackHealthTests {
    static let silent: Float = 0, room: Float = 0.0008, speech: Float = 0.06

    /// Ten readings a second. Returns what was noticed, and when.
    static func run(_ seconds: Double, _ health: inout TrackHealth, from start: Double = 0, you: (Double) -> Float, others: (Double) -> Float, muted: (Double) -> Bool = { _ in false }) -> [(TrackHealth.Notice, Double)] {
        stride(from: start, to: start + seconds, by: 0.1).compactMap { at in health.take(you: you(at), others: others(at), isMuted: muted(at), at: at).map { ($0, at) } }
    }
    /// Talks for three seconds and breathes for one.
    static func talking(_ at: Double) -> Float { at.truncatingRemainder(dividingBy: 4) < 3 ? speech : room }

    @Test("A microphone that is dead while the others talk is reported within thirty seconds, once")
    func deadMicrophone() {
        var health = TrackHealth(expectsOthers: true)
        let found = Self.run(300, &health, you: { _ in Self.silent }, others: Self.talking)
        #expect(found.map(\.0) == [.cannotHearYou] && found[0].1 <= 30)
    }

    @Test("A call from which nothing ever came is reported while you talk")
    func deadCall() {
        var health = TrackHealth(expectsOthers: true)
        let found = Self.run(300, &health, you: Self.talking, others: { _ in Self.silent })
        #expect(found.map(\.0) == [.cannotHearOthers] && found[0].1 <= 30)
        // Nobody else was expected: a recording of a room.
        var alone = TrackHealth(expectsOthers: false)
        #expect(Self.run(300, &alone, you: Self.talking, others: { _ in Self.silent }).isEmpty)
    }

    @Test("A recording of a room that hears nothing at all is reported, and a quiet room is not")
    func hearsNothing() {
        var alone = TrackHealth(expectsOthers: false)
        let found = Self.run(300, &alone, you: { _ in Self.silent }, others: { _ in Self.silent })
        #expect(found.map(\.0) == [.hearsNothing] && found[0].1 <= 35)
        var quiet = TrackHealth(expectsOthers: false)
        #expect(Self.run(300, &quiet, you: { _ in Self.room }, others: { _ in Self.silent }).isEmpty)
        var muted = TrackHealth(expectsOthers: false)
        #expect(Self.run(300, &muted, you: { _ in Self.silent }, others: { _ in Self.silent }, muted: { _ in true }).isEmpty)
        // Somebody else may have nothing to say, and that is not for this to judge.
        var call = TrackHealth(expectsOthers: true)
        #expect(Self.run(300, &call, you: { _ in Self.silent }, others: { _ in Self.silent }).isEmpty)
    }

    @Test("Somebody who listens is not a broken microphone, and a speech is not a broken call")
    func quietPeople() {
        var listener = TrackHealth(expectsOthers: true)
        #expect(Self.run(1_800, &listener, you: { _ in Self.room }, others: Self.talking).isEmpty)
        // The others greeted, and then you talked for three minutes.
        var speaker = TrackHealth(expectsOthers: true)
        #expect(Self.run(200, &speaker, you: Self.talking, others: { $0 < 10 ? Self.speech : Self.silent }).isEmpty)
    }

    @Test("A mute is your own doing")
    func muted() {
        var health = TrackHealth(expectsOthers: true)
        #expect(Self.run(120, &health, you: { _ in Self.silent }, others: Self.talking, muted: { _ in true }).isEmpty)
        // Once it is open again it is watched from then on.
        let after = Self.run(60, &health, from: 120, you: { _ in Self.silent }, others: Self.talking)
        #expect(after.map(\.0) == [.cannotHearYou] && after[0].1 >= 140)
    }

    @Test("A call that goes dead in the middle is noticed too, only later")
    func diesLater() {
        var health = TrackHealth(expectsOthers: true)
        let found = Self.run(900, &health, you: Self.talking, others: { $0 < 60 ? Self.talking($0) : Self.silent })
        #expect(found.map(\.0) == [.cannotHearOthers] && (300...420).contains(found[0].1))
    }

    @Test("Nothing at all is a pause, and not a fault")
    func nothing() {
        var health = TrackHealth(expectsOthers: true)
        #expect(Self.run(600, &health, you: { _ in Self.silent }, others: { _ in Self.silent }).isEmpty)
    }

    @Test("It is taken back when the sound comes")
    func recovers() {
        var health = TrackHealth(expectsOthers: true)
        _ = Self.run(60, &health, you: Self.talking, others: { _ in Self.silent })
        #expect(health.current == .cannotHearOthers)
        _ = Self.run(2, &health, from: 60, you: Self.talking, others: { _ in Self.speech })
        #expect(health.current == nil)
    }
}
