import Foundation
#if canImport(IOKit)
import IOKit.ps
#endif

public enum PowerSource {
    /// Below this, on battery, reading a meeting is not worth what it costs.
    static let enough = 30

    /// For listening again, which takes more than reading does.
    @Sendable public static func isPlenty() -> Bool { !ProcessInfo.processInfo.isLowPowerModeEnabled && isEnough(50) }
    /// On the charger.
    @Sendable public static func isCharging() -> Bool { isEnough(101) }

    /// Plugged in, or with battery to spare. A Mac with no battery is plugged in.
    @Sendable public static func isEnough() -> Bool { isEnough(enough) }

    private static func isEnough(_ enough: Int) -> Bool {
        #if os(macOS)
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let facts = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  facts[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
                  let level = facts[kIOPSCurrentCapacityKey] as? Int else { continue }
            return level >= enough
        }
        #endif
        return true
    }
}
