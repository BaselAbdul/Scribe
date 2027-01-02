#if os(macOS)
import Foundation
import Testing
@testable import ScribeAudio
@testable import ScribeCore

/// The night shift: old meetings, one by one, while the Mac charges and nobody is there.
@Suite("CatchUp")
@MainActor
struct CatchUpTests {
    final class World { var isFree = false, started: [UUID] = [], busy = false }

    func make(_ world: World, _ defaults: UserDefaults) -> CatchUp {
        CatchUp(defaults: defaults, isFree: { world.isFree }, isBusy: { world.busy }, start: { world.started.append($0); world.busy = true })
    }
    func defaults() -> UserDefaults { UserDefaults(suiteName: "\(NSTemporaryDirectory())catchup-\(UUID().uuidString)")! }

    @Test("Nothing happens until it is asked for, and then only when the Mac is free")
    func waits() {
        let world = World(), ids = (0..<3).map { _ in UUID() }, work = make(world, defaults())
        world.isFree = true; work.look()
        #expect(world.started.isEmpty)
        world.isFree = false
        work.plan(ids); work.look()
        #expect(world.started.isEmpty && work.remaining == 3 && work.total == 3)
        world.isFree = true; work.look(); work.look()
        #expect(world.started == [ids[0]], "One at a time")
    }

    @Test("It goes on after each one, and stops starting when somebody comes back")
    func oneByOne() {
        let world = World(), ids = (0..<3).map { _ in UUID() }, work = make(world, defaults())
        work.plan(ids); world.isFree = true; work.look()
        world.busy = false; work.settled(ids[0])
        #expect(world.started == Array(ids[..<2]) && work.remaining == 2)
        world.isFree = false; world.busy = false; work.settled(ids[1])
        #expect(world.started.count == 2 && work.remaining == 1)
    }

    @Test("An interrupted night carries on the next one")
    func carriesOn() {
        let world = World(), ids = (0..<3).map { _ in UUID() }, store = defaults()
        let first = make(world, store)
        first.plan(ids); world.isFree = true; first.look(); world.busy = false; world.isFree = false; first.settled(ids[0])
        let next = World(), second = make(next, store)
        #expect(second.remaining == 2 && second.total == 3)
        next.isFree = true; second.look()
        #expect(next.started == [ids[1]])
    }

    @Test("It can be given up, and a deleted meeting is not waited for")
    func stops() {
        let world = World(), ids = (0..<3).map { _ in UUID() }, work = make(world, defaults())
        work.plan(ids); work.forget(ids[0]); world.isFree = true; work.look()
        #expect(world.started == [ids[1]])
        work.stop(); world.busy = false; work.look()
        #expect(world.started.count == 1 && work.remaining == 0 && !work.isPlanned)
    }

    @Test("Something else that was finished does not count")
    func others() {
        let world = World(), ids = [UUID()], work = make(world, defaults())
        work.plan(ids); work.settled(UUID())
        #expect(work.remaining == 1)
    }
}
#endif
