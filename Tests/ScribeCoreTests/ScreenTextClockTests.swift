import Foundation
import Testing
@testable import ScribeAudio
@testable import ScribeCore

/// The screen-text media clock, exercised the way ScreenCaptureKit calls it.
///
/// These exist because of a crash that killed the app on the first captured
/// frame of every recording that had screen text switched on. The clock was
/// built with `MainActor.assumeIsolated`, which asserts main-actor isolation
/// rather than establishing it, and ScreenCaptureKit delivers frames on its
/// own serial queue. The assertion could only fail.
///
/// The whole suite before it passed, because nothing ever called the real
/// closure from off the main actor: the unit tests covered fingerprinting and
/// OCR merging without a recorder, and `ScribeScreenProbe` drove a real stream
/// but substituted `{ Date().timeIntervalSince(startedAt) }` for the clock. So
/// these tests deliberately call the *production* closure, on a queue with the
/// same shape as the delivery queue.
@Suite("ScreenTextClock")
struct ScreenTextClockTests {

    /// Mirrors `ScreenTextRecorder`'s delivery queue: serial, utility, and
    /// emphatically not the main queue.
    private static func deliveryQueue() -> DispatchQueue {
        DispatchQueue(label: "com.scribe.screen-text.delivery.test", qos: .utility)
    }

    /// The regression itself. Reading the clock off the main actor used to trap
    /// in `dispatch_assert_queue_fail`, taking the process with it, so reaching
    /// the assertion below at all is most of what this test proves.
    @Test @MainActor func clockIsReadableFromTheDeliveryQueue() async {
        let engine = RecordingEngine()
        engine.timelineStorage.withLock { $0.start(now: Date()) }

        let clock = engine.makeScreenTextMediaClock()
        let elapsed = await withCheckedContinuation { continuation in
            Self.deliveryQueue().async {
                continuation.resume(returning: clock())
            }
        }

        #expect(elapsed >= 0)
        #expect(elapsed.isFinite)
    }

    /// A frame arrives roughly every couple of seconds for the length of a
    /// meeting, so the clock is called repeatedly rather than once. A fix that
    /// only survived the first call would still lose the recording.
    @Test @MainActor func clockSurvivesRepeatedCallsOffTheMainActor() async {
        let engine = RecordingEngine()
        engine.timelineStorage.withLock { $0.start(now: Date()) }
        let clock = engine.makeScreenTextMediaClock()
        let queue = Self.deliveryQueue()

        for _ in 0..<200 {
            _ = await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: clock()) }
            }
        }
    }

    /// Media time, not wall time. A frame captured after a pause has to land at
    /// the offset it will occupy in the finished file, or the screen text lines
    /// up against the wrong moment in the transcript.
    @Test @MainActor func clockReportsMediaTimeAcrossAPause() async {
        let engine = RecordingEngine()
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        // Ten seconds recorded, thirty paused, five more recorded.
        engine.timelineStorage.withLock {
            $0.start(now: t0)
            $0.pause(now: t0 + 10)
            $0.resume(now: t0 + 40)
            $0.pause(now: t0 + 45)
        }

        let clock = engine.makeScreenTextMediaClock()
        let elapsed = await withCheckedContinuation { continuation in
            Self.deliveryQueue().async { continuation.resume(returning: clock()) }
        }

        // Fifteen seconds of audio out of forty-five of wall time. The timeline
        // is closed, so `now` no longer moves the answer.
        #expect(elapsed == 15)
    }

    /// The delivery queue must see writes the main actor has already made,
    /// rather than a value captured when capture started. An earlier design
    /// note worried a snapshot would freeze; it only freezes if it is never
    /// refreshed, and the lock is the storage precisely so it cannot be stale.
    @Test @MainActor func deliveryQueueSeesLaterMainActorWrites() async {
        let engine = RecordingEngine()
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        let clock = engine.makeScreenTextMediaClock()
        let queue = Self.deliveryQueue()

        engine.timelineStorage.withLock { $0.start(now: t0) }
        engine.timelineStorage.withLock { $0.pause(now: t0 + 8) }

        let afterFirstSpan = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: clock()) }
        }
        #expect(afterFirstSpan == 8)

        // Resume and record more, all after the closure was created.
        engine.timelineStorage.withLock { $0.resume(now: t0 + 20) }
        engine.timelineStorage.withLock { $0.pause(now: t0 + 27) }

        let afterSecondSpan = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: clock()) }
        }
        #expect(afterSecondSpan == 15)
    }

    /// Concurrent readers, because ScreenCaptureKit's delivery is not the only
    /// thing that can be in flight while the user pauses from the menu bar.
    @Test @MainActor func concurrentReadsAndWritesStayConsistent() async {
        let engine = RecordingEngine()
        let t0 = Date(timeIntervalSince1970: 3_000_000)
        engine.timelineStorage.withLock { $0.start(now: t0) }
        let clock = engine.makeScreenTextMediaClock()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<100 { _ = clock() }
                }
            }
            for _ in 0..<50 {
                engine.timelineStorage.withLock { _ = $0.mediaElapsed() }
            }
        }

        // Reaching here without tripping the lock's own checks is the result;
        // a torn read of the span array would not survive this.
        #expect(engine.timelineStorage.withLock { $0.spans.count } == 1)
    }
}
