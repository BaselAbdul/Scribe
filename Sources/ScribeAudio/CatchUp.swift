#if os(macOS)
import Foundation
import Observation

/// Brings old meetings up to date, one after another, while nobody needs the Mac.
///
/// Listening to sixty hours again takes longer than one night. What is left is written down,
/// so that the next night goes on where this one ended.
@MainActor
@Observable
public final class CatchUp {
    public private(set) var total = 0
    private var left: [UUID] = []
    public var remaining: Int { left.count }
    public var isPlanned: Bool { !left.isEmpty }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isFree: () -> Bool
    @ObservationIgnored private let isBusy: () -> Bool
    @ObservationIgnored private let start: (UUID) -> Void
    @ObservationIgnored private var watch: Task<Void, Never>?

    /// - Parameters:
    ///   - isFree: whether the Mac is charging and nobody is using it.
    ///   - isBusy: whether something is being listened to already.
    public init(defaults: UserDefaults = .standard, isFree: @escaping () -> Bool, isBusy: @escaping () -> Bool, start: @escaping (UUID) -> Void) {
        self.defaults = defaults
        self.isFree = isFree
        self.isBusy = isBusy
        self.start = start
        left = (defaults.stringArray(forKey: "catchUp") ?? []).compactMap(UUID.init(uuidString:))
        total = max(left.count, defaults.integer(forKey: "catchUpTotal"))
        if isPlanned { keepLooking() }
    }

    public func plan(_ ids: [UUID]) {
        left = ids
        total = ids.count
        save()
        keepLooking()
    }

    public func stop() {
        left = []
        total = 0
        save()
        watch?.cancel()
    }

    /// Starts the next one if this is a good moment.
    public func look() {
        guard let next = left.first, !isBusy(), isFree() else { return }
        start(next)
    }

    /// One was dealt with, whether or not it became better.
    public func settled(_ id: UUID) {
        guard left.contains(id) else { return }
        left.removeAll { $0 == id }
        if left.isEmpty { total = 0; watch?.cancel() }
        save()
        look()
    }

    public func forget(_ id: UUID) {
        guard left.contains(id) else { return }
        left.removeAll { $0 == id }
        save()
    }

    private func save() {
        defaults.set(left.map(\.uuidString), forKey: "catchUp")
        defaults.set(total, forKey: "catchUpTotal")
    }

    private func keepLooking() {
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, let self else { return }
                self.look()
            }
        }
    }
}
#endif
