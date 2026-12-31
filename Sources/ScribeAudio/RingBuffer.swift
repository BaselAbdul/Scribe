import Foundation
import os

/// Fixed-capacity float ring buffer for handing audio from a capture callback
/// to the mixer.
///
/// The microphone tap and the system-audio IOProc run on different threads with
/// different clocks, so each source gets its own buffer and the mixer pulls
/// from both. Capacity is generous (several seconds) because the mixer runs on
/// a timer rather than in lockstep with either callback.
final class RingBuffer: @unchecked Sendable {

    private let capacity: Int
    private var storage: [Float]
    private var writeIndex = 0
    private var readIndex = 0
    private var count = 0
    private let lock = OSAllocatedUnfairLock()

    /// Number of frames currently buffered. Used by the drift compensator.
    var available: Int {
        lock.withLockUnchecked { count }
    }

    var capacityFrames: Int { capacity }

    init(capacity: Int) {
        self.capacity = capacity
        self.storage = [Float](repeating: 0, count: capacity)
    }

    /// Appends samples, discarding the oldest data on overflow.
    ///
    /// Dropping the oldest rather than the newest keeps the mixer close to
    /// real time if it ever falls behind, which matters more for a recorder
    /// than preserving a stale backlog.
    func write(_ samples: UnsafePointer<Float>, count n: Int) {
        guard n > 0 else { return }
        lock.withLockUnchecked {
            for i in 0..<n {
                storage[writeIndex] = samples[i]
                writeIndex = (writeIndex + 1) % capacity
                if count == capacity {
                    readIndex = (readIndex + 1) % capacity
                } else {
                    count += 1
                }
            }
        }
    }

    /// Reads exactly `n` frames, zero-filling any shortfall.
    /// Returns the number of real (non-zero-filled) frames read.
    @discardableResult
    func read(into out: UnsafeMutablePointer<Float>, count n: Int) -> Int {
        lock.withLockUnchecked {
            let real = min(n, count)
            for i in 0..<real {
                out[i] = storage[readIndex]
                readIndex = (readIndex + 1) % capacity
            }
            if real < n {
                for i in real..<n { out[i] = 0 }
            }
            count -= real
            return real
        }
    }

    /// Everything currently buffered, oldest first, without consuming it.
    ///
    /// The mixer never wants this — it drains, because audio it has already
    /// mixed is audio it must not mix again. Always Listening wants exactly the
    /// opposite: a buffer sized to the pre-roll, continuously overwritten, read
    /// only at the moment speech is detected and read whole. `write` already
    /// drops the oldest frames on overflow, so a ring of that size is
    /// permanently holding the last two seconds and nothing else; this is the
    /// only piece that was missing.
    func snapshot() -> [Float] {
        lock.withLockUnchecked {
            guard count > 0 else { return [] }
            var out = [Float](repeating: 0, count: count)
            var index = readIndex
            for i in 0..<count {
                out[i] = storage[index]
                index = (index + 1) % capacity
            }
            return out
        }
    }

    /// Discards `n` frames without reading them. Used to shed accumulated
    /// drift when one source's clock runs faster than the other's.
    func discard(_ n: Int) {
        lock.withLockUnchecked {
            let d = min(n, count)
            readIndex = (readIndex + d) % capacity
            count -= d
        }
    }

    func reset() {
        lock.withLockUnchecked {
            readIndex = 0
            writeIndex = 0
            count = 0
        }
    }
}
