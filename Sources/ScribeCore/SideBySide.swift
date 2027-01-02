import Foundation

extension Array where Element: Sendable {
    /// Like `map`, with as many at once as the machine has cores for. For reading many files:
    /// a library of some years is opened in a fraction of the time.
    public func sideBySide<Result: Sendable>(_ work: @Sendable (Element) -> Result) -> [Result] {
        guard count > 1 else { return map(work) }
        return [Result](unsafeUninitializedCapacity: count) { buffer, filled in
            // Each turn writes its own place, and nobody reads before all are done.
            nonisolated(unsafe) let places = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: count) { (places + $0).initialize(to: work(self[$0])) }
            filled = count
        }
    }
}
