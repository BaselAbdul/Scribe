import Foundation
import Observation

/// Polls free disk space so a long meeting degrades gracefully instead of
/// dying when the volume fills.
///
/// Uses `volumeAvailableCapacityForImportantUsage`, which reports what is
/// genuinely available to us — it accounts for purgeable space, unlike
/// `volumeAvailableCapacity`, which under-reports on APFS and would trip the
/// guard early.
@MainActor
@Observable
public final class DiskGuard {

    public enum Level: Sendable, Equatable {
        case ok
        /// Below the warning threshold — tell the user, keep recording.
        case warning
        /// Below the critical threshold — auto-pause.
        case critical
    }

    public private(set) var availableBytes: Int64 = 0
    public private(set) var level: Level = .ok
    public private(set) var lastChecked: Date?

    /// Called when the level *becomes* critical, once per transition, so the
    /// engine can auto-pause without being spammed every poll.
    public var onCritical: (@MainActor () -> Void)?

    private let directory: URL
    private var warningBytes: Int64
    private var criticalBytes: Int64
    private var timer: Timer?

    public init(directory: URL,
                warningBytes: Int64 = SettingsDefaults.diskWarningBytes,
                criticalBytes: Int64 = SettingsDefaults.diskCriticalBytes) {
        self.directory = directory
        self.warningBytes = warningBytes
        self.criticalBytes = criticalBytes
        refresh()
    }

    public func updateThresholds(warning: Int64, critical: Int64) {
        warningBytes = warning
        criticalBytes = critical
        refresh()
    }

    /// 30 s is frequent enough to catch a filling disk well before the
    /// critical threshold, and cheap enough to be irrelevant to battery.
    public func startMonitoring(interval: TimeInterval = 30) {
        stopMonitoring()
        refresh()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    public func refresh() {
        availableBytes = Self.availableCapacity(at: directory)
        lastChecked = Date()

        let newLevel: Level
        if availableBytes <= criticalBytes {
            newLevel = .critical
        } else if availableBytes <= warningBytes {
            newLevel = .warning
        } else {
            newLevel = .ok
        }

        let wasCritical = level == .critical
        level = newLevel
        if newLevel == .critical && !wasCritical {
            onCritical?()
        }
    }

    /// Nearest existing ancestor is used because the session directory may not
    /// exist yet on the first poll.
    public static func availableCapacity(at url: URL) -> Int64 {
        let fm = FileManager.default
        var probe = url
        while !fm.fileExists(atPath: probe.path) && probe.pathComponents.count > 1 {
            probe = probe.deletingLastPathComponent()
        }
        let values = try? probe.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let bytes = values?.volumeAvailableCapacityForImportantUsage {
            return Int64(bytes)
        }
        // Fall back to statfs if the resource key is unavailable.
        if let attrs = try? fm.attributesOfFileSystem(forPath: probe.path),
           let free = attrs[.systemFreeSize] as? NSNumber {
            return free.int64Value
        }
        return 0
    }

    public var formattedAvailable: String {
        ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file)
    }

    /// Rough recording headroom at the current bit rate, for the UI.
    /// Two AAC sources at 64 kbps is about 58 MB/hour all in.
    public func estimatedHoursRemaining(bitRatePerSource: Int, sources: Int = 2) -> Double {
        let bytesPerSecond = Double(bitRatePerSource * max(1, sources)) / 8.0
        guard bytesPerSecond > 0 else { return 0 }
        let usable = Double(max(0, availableBytes - criticalBytes))
        return usable / bytesPerSecond / 3600.0
    }
}
