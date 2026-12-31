import Darwin
import Foundation
import MachO

/// Self-measurement for the soak test.
///
/// A multi-hour recording either holds steady or it does not, and the only way
/// to tell is to sample from inside the process. Reading `ps` from outside
/// gives resident size but says nothing about file descriptors, and the
/// interesting leaks here are descriptors — every rolling segment opens an
/// `AVAudioFile` — and Core Audio objects, which are not memory at all.
public enum ProcessDiagnostics {

    /// Resident set size in bytes: physical memory actually held.
    ///
    /// `phys_footprint` rather than `resident_size`, because that is the number
    /// macOS itself uses for memory pressure and jetsam decisions, and it
    /// counts compressed and IOKit-mapped memory that `resident_size` misses.
    public static func residentBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size)
                  / mach_msg_type_number_t(MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return UInt64(info.phys_footprint)
    }

    /// How many file descriptors this process currently has open.
    ///
    /// One `proc_pidinfo` call that asks only for the buffer size, rather than
    /// probing the descriptor table with `fcntl`. That matters because this is
    /// sampled from the status tick four times a second for hours: walking a
    /// 65 536-entry table each time would cost more CPU than the recorder and
    /// would distort the very measurement it exists to take.
    ///
    /// macOS only. `libproc` is not in the iOS SDK — `proc_pidinfo` is there in
    /// the dylib but not declared in any public header, and reaching for it
    /// anyway would be a private-API use that App Review rejects for a number
    /// that only the soak test reads. The sentinel below is the same one the
    /// call returns on failure, so callers already handle it.
    public static func openFileDescriptorCount() -> Int {
        #if os(macOS)
        let needed = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return -1 }
        return Int(needed) / MemoryLayout<proc_fdinfo>.stride
        #else
        return -1
        #endif
    }

    /// Entries in this task's Mach port name space.
    ///
    /// Every Core Audio object — a process tap, an aggregate device, an IOProc
    /// — is backed by a port to `coreaudiod`. A tap that is created and never
    /// destroyed shows up here as a steadily climbing number even while
    /// resident memory stays perfectly flat, which is exactly the shape the
    /// soak test is looking for.
    public static func machPortCount() -> Int {
        var info = ipc_info_space_basic_t()
        guard mach_port_space_basic_info(mach_task_self_, &info) == KERN_SUCCESS else {
            return -1
        }
        return Int(info.iisb_table_inuse)
    }

    /// One sample, for the soak-test log.
    public struct Sample: Sendable, Codable {
        public var at: Date
        public var residentBytes: UInt64
        public var openFileDescriptors: Int
        public var machPorts: Int
        public var leakedAggregateDevices: Int

        public init() {
            at = Date()
            residentBytes = ProcessDiagnostics.residentBytes()
            openFileDescriptors = ProcessDiagnostics.openFileDescriptorCount()
            machPorts = ProcessDiagnostics.machPortCount()
            #if os(macOS)
            leakedAggregateDevices = AudioDevices.leakedScribeAggregateUIDs().count
            #else
            // There are no aggregate devices to leak: iOS has no HAL, and the
            // only capture path is the audio session's own input.
            leakedAggregateDevices = 0
            #endif
        }
    }
}
