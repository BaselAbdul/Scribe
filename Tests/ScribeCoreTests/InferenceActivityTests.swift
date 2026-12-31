import Foundation
import Testing
@testable import ScribeCore

/// The invariant that keeps quitting Scribe from crashing it.
///
/// whisper.cpp sits on ggml's Metal backend, whose process-global device is
/// destroyed by a C++ static destructor that `exit(3)` runs. A thread inside
/// `whisper_encode_internal` when that happens walks freed tensor buffers, and
/// the app died that way three times in half an hour — twice as a `SIGSEGV` at
/// a wild address in the backend scheduler, once as ggml's own assertion in
/// `ggml_metal_rsets_free` noticing its resource sets were still outstanding.
///
/// `ProcessExit` avoids the destructors entirely, but that alone would only
/// narrow the window rather than close it: whatever inference was running gets
/// abandoned, and anything that starts during the wind-down re-opens it. So the
/// gate below has to do two separate things, and both are tested here — count
/// what is running, and refuse what has not started yet.
///
/// Tested against a gate of the suite's own rather than `InferenceActivity
/// .shared`, because sealing the shared one would refuse whisper to every other
/// test in the run.
@Suite("Inference quiescence")
struct InferenceActivityTests {

    @Test("a sealed gate refuses work that has not started")
    func sealRefusesNewWork() {
        let gate = InferenceActivity()
        #expect(gate.begin())
        gate.end()

        gate.seal(waitingUpTo: 0)
        #expect(gate.isSealed)
        #expect(!gate.begin(), "a call admitted after the seal is a call that can outlive the GPU")
    }

    @Test("withRegistration does not run its body once sealed")
    func withRegistrationRefusesOnceSealed() {
        let gate = InferenceActivity()
        gate.seal(waitingUpTo: 0)

        var ran = false
        #expect(throws: InferenceActivity.InferenceSealed.self) {
            try gate.withRegistration { ran = true }
        }
        #expect(!ran, "the body is the whisper call; running it is the crash")
    }

    @Test("the gate counts what is in flight and balances again")
    func inFlightIsBalanced() throws {
        let gate = InferenceActivity()
        #expect(gate.inFlightCount == 0)

        try gate.withRegistration {
            #expect(gate.inFlightCount == 1)
            try gate.withRegistration {
                #expect(gate.inFlightCount == 2, "the two contexts run on separate queues")
            }
            #expect(gate.inFlightCount == 1)
        }
        #expect(gate.inFlightCount == 0)
    }

    @Test("a throwing call still leaves the gate")
    func failedCallStillEnds() {
        let gate = InferenceActivity()
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try gate.withRegistration { throw Boom() }
        }
        #expect(gate.inFlightCount == 0, "a failed inference must not wedge the shutdown path")
    }

    @Test("sealing waits for work that is already running")
    func sealWaitsForInFlightWork() {
        let gate = InferenceActivity()
        #expect(gate.begin())

        // Stands in for a language-ID window already on the GPU: the seal must
        // not return until it has finished.
        let released = Date().addingTimeInterval(0.2)
        Thread.detachNewThread {
            Thread.sleep(until: released)
            gate.end()
        }

        let drained = gate.seal(waitingUpTo: 5)
        #expect(drained, "the seal gave up on work that was going to finish")
        #expect(Date() >= released, "the seal returned before the call it was waiting for")
        #expect(gate.inFlightCount == 0)
    }

    @Test("sealing gives up rather than hanging the quit")
    func sealTimesOutOnStuckWork() {
        let gate = InferenceActivity()
        #expect(gate.begin())

        let started = Date()
        let drained = gate.seal(waitingUpTo: 0.15)
        #expect(!drained, "a call that never ends must be reported, not waited on forever")
        #expect(Date().timeIntervalSince(started) < 3,
                "quitting cannot block on inference that is not coming back")

        gate.end()
    }

    /// The bug that survived the first fix.
    ///
    /// `ProcessExit.interceptNormalExit` installs an `atexit` handler, and
    /// `atexit` runs handlers in reverse registration order, so ours is only
    /// useful if it is registered *after* ggml's. The first attempt assumed
    /// ggml registered at dyld load and installed at launch, which put ours
    /// first in the list and therefore last to run — measured at ten crashes
    /// out of ten on Cmd-Q. ggml actually registers when the Metal device is
    /// first created, so the earliest safe moment is the end of the first
    /// native call, and this flag is how that moment is known.
    @Test("the gate reports whether native code has run yet")
    func nativeCodeFlagTracksFirstCall() throws {
        let gate = InferenceActivity()
        #expect(!gate.hasRunNativeCode, "nothing has run, so ggml has not registered anything")

        try gate.withRegistration {}
        #expect(gate.hasRunNativeCode)
    }

    @Test("a native call that threw still counts as having run")
    func nativeCodeFlagSetByFailedCall() {
        let gate = InferenceActivity()
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try gate.withRegistration { throw Boom() }
        }
        // The call reached whisper and whisper reached Metal; that it then
        // failed says nothing about whether a device was created.
        #expect(gate.hasRunNativeCode)
    }

    @Test("concurrent calls from several queues are all accounted for")
    func concurrentRegistrationsAreCounted() {
        let gate = InferenceActivity()
        let group = DispatchGroup()
        let entered = DispatchSemaphore(value: 0)
        let hold = DispatchSemaphore(value: 0)
        let workers = 8

        for _ in 0..<workers {
            DispatchQueue.global().async(group: group) {
                guard gate.begin() else { return }
                entered.signal()
                hold.wait()
                gate.end()
            }
        }
        for _ in 0..<workers { entered.wait() }
        #expect(gate.inFlightCount == workers)

        for _ in 0..<workers { hold.signal() }
        group.wait()
        #expect(gate.inFlightCount == 0)
    }
}
