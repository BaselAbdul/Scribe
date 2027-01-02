import Foundation

/// How much memory can be had without pushing something else out of it.
public enum MemoryRoom {
    public static func free() -> Int64 {
        var facts = vm_statistics64(), count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &facts) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) } }
        guard status == KERN_SUCCESS else { return .max }
        // What has not been used for a while, and files that can be read again.
        return (Int64(facts.free_count) + Int64(facts.inactive_count) + Int64(facts.purgeable_count)) * Int64(getpagesize())
    }

    /// What macOS itself thinks: 1 is calm, 2 is crowded, 4 is as bad as it gets.
    public static var pressure: Int {
        var level: Int32 = 1, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? Int(level) : 1
    }

    /// Whether something large may be loaded now.
    @Sendable public static func isCalm() -> Bool { pressure < 2 }

    public static func isEnough(for bytes: Int64) -> Bool { free() >= bytes }
}
