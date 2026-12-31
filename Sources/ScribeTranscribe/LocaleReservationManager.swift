import Foundation
import os
#if canImport(Speech)
import Speech
#endif

/// Owns every `AssetInventory` locale reservation Scribe holds.
///
/// Reservations are a global resource capped at five, and prior measurement on
/// this machine established three things that make a single owner necessary:
///
/// * `assetInstallationRequest(supporting:)` **silently consumes a
///   reservation** as a side effect, so slots disappear without anyone calling
///   `reserve`.
/// * Reservations **leak across processes**. A spike that exited without
///   releasing left `mul_IN` held, and it was still held when the next process
///   started. So teardown has to be unconditional, and startup has to cope
///   with a dirty slate.
/// * `reserve(locale:)` returns **"was newly reserved", not "succeeded"**.
///   Calling it twice for the same locale returns `true` then `false`, and the
///   locale is reserved either way. Treating `false` as failure is the bug
///   this actor exists to make impossible.
@available(macOS 26, iOS 26, *)
public actor LocaleReservationManager {

    public static let shared = LocaleReservationManager()

    private let log = Logger(subsystem: "com.scribe.app", category: "LocaleReservation")

    /// Locales this process reserved, most recently used last, so the front of
    /// the array is the least-recently-used eviction candidate.
    private var held: [Locale] = []
    /// Reservations that already existed when this process started. Released
    /// on teardown along with everything else: leaving another process's leak
    /// in place would permanently shrink the budget, and there is no way to
    /// tell a live reservation from an abandoned one.
    private var preExisting: [Locale] = []
    private var didSnapshotStartupState = false

    public init() {}

    public var budget: Int { AssetInventory.maximumReservedLocales }

    /// What the system currently reports, which is the only trustworthy view
    /// given that other processes can hold slots.
    public var systemReservedLocales: [Locale] {
        get async { await AssetInventory.reservedLocales }
    }

    public var locallyHeldLocales: [Locale] { held }

    /// Records the reservations that were already present, once per process.
    private func snapshotStartupStateIfNeeded() async {
        guard !didSnapshotStartupState else { return }
        didSnapshotStartupState = true
        preExisting = await AssetInventory.reservedLocales
        if !preExisting.isEmpty {
            log.warning("""
                reservations already held at startup: \
                \(self.preExisting.map(\.identifier).joined(separator: ", ")) \
                — these leaked from an earlier process and will be released on teardown
                """)
        }
    }

    /// Reserves `locale`, evicting the least-recently-used reservation if the
    /// budget is full.
    ///
    /// Returns the locale as the system actually resolved it, which is not
    /// always the one asked for: `ur_PK` resolves to whatever equivalent the
    /// installed asset set provides.
    @discardableResult
    public func reserve(_ locale: Locale) async throws -> Locale {
        await snapshotStartupStateIfNeeded()

        guard let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw TranscriptionError.localeUnsupported(locale.identifier)
        }

        if let index = held.firstIndex(where: { $0.identifier == resolved.identifier }) {
            // Already ours: move to the back of the LRU order and do nothing
            // else. Re-reserving would return false and mean nothing.
            let existing = held.remove(at: index)
            held.append(existing)
            return existing
        }

        let systemHeld = await AssetInventory.reservedLocales
        if systemHeld.count >= budget {
            guard try await evictOne(excluding: resolved) else {
                throw TranscriptionError.localeBudgetExhausted(budget)
            }
        }

        do {
            // The Bool is "was newly reserved". Discarded deliberately: false
            // here means "it was already reserved", which is a success.
            _ = try await AssetInventory.reserve(locale: resolved)
        } catch {
            // One retry after shedding a slot, in case the count read above
            // raced another process.
            guard try await evictOne(excluding: resolved) else {
                throw TranscriptionError.localeBudgetExhausted(budget)
            }
            _ = try await AssetInventory.reserve(locale: resolved)
        }
        held.append(resolved)
        log.info("reserved \(resolved.identifier); held=\(self.held.count)/\(self.budget)")
        return resolved
    }

    /// Releases the least-recently-used reservation, preferring one of ours.
    /// Returns false when there is nothing releasable left.
    private func evictOne(excluding keep: Locale) async throws -> Bool {
        if let victim = held.first(where: { $0.identifier != keep.identifier }) {
            await release(victim)
            return true
        }
        // Nothing of ours to give up, so fall back to a leaked reservation
        // from a previous process rather than failing outright.
        if let stale = preExisting.first(where: { $0.identifier != keep.identifier }) {
            _ = await AssetInventory.release(reservedLocale: stale)
            preExisting.removeAll { $0.identifier == stale.identifier }
            log.info("released leaked reservation \(stale.identifier) to free a slot")
            return true
        }
        return false
    }

    public func release(_ locale: Locale) async {
        _ = await AssetInventory.release(reservedLocale: locale)
        held.removeAll { $0.identifier == locale.identifier }
        log.info("released \(locale.identifier); held=\(self.held.count)")
    }

    /// Releases everything, including reservations inherited from a previous
    /// process. Idempotent, and safe to call from a termination handler.
    ///
    /// Verification asserts `AssetInventory.reservedLocales` is empty after
    /// this, so it deliberately clears the whole set rather than just its own.
    public func releaseAll() async {
        let systemHeld = await AssetInventory.reservedLocales
        for locale in systemHeld {
            _ = await AssetInventory.release(reservedLocale: locale)
        }
        held.removeAll()
        preExisting.removeAll()
        let remaining = await AssetInventory.reservedLocales
        if remaining.isEmpty {
            log.info("all locale reservations released")
        } else {
            log.error("""
                reservations still held after releaseAll: \
                \(remaining.map(\.identifier).joined(separator: ", "))
                """)
        }
    }

    /// Ensures the assets backing `modules` are on disk, reporting download
    /// progress.
    ///
    /// A `nil` installation request means everything is already installed —
    /// that is success, not an error, and reading it as an error was a trap the
    /// spikes hit. Note also that `AssetInventory.status(forModules:)` cannot
    /// be used to answer "is this installed": it reports `.installed` while a
    /// locale is reserved and `.supported` once released, for an unchanged set
    /// of files on disk.
    public func ensureAssetsInstalled(for modules: [any SpeechModule],
                                      progress: (@Sendable (Double) -> Void)? = nil) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules) else {
            progress?(1)
            return
        }
        let observation: NSKeyValueObservation? = progress.map { report in
            request.progress.observe(\.fractionCompleted, options: [.initial, .new]) { p, _ in
                report(p.fractionCompleted)
            }
        }
        defer { observation?.invalidate() }
        do {
            try await request.downloadAndInstall()
            progress?(1)
        } catch {
            throw TranscriptionError.assetInstallationFailed(error.localizedDescription)
        }
    }
}
