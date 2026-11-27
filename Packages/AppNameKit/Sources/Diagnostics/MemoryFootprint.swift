import Darwin

/// Physical footprint of the current process (`phys_footprint` via `task_info`), the number the
/// memory budget is defined in. Not RSS.
public enum MemoryFootprint {
    public static func current() -> UInt64? {
        vmInfo()?.phys_footprint
    }

    /// The highest `phys_footprint` this process has reached so far (the kernel's ledger peak).
    public static func peak() -> UInt64? {
        vmInfo().map { UInt64(max($0.ledger_phys_footprint_peak, 0)) }
    }

    /// Hands pages that malloc has freed but still holds back to the system, so the footprint reflects
    /// live memory rather than fragmentation left by earlier work (principles.md, memory budget).
    public static func relievePressure() {
        malloc_zone_pressure_relief(nil, 0)
    }

    /// The footprint after `relievePressure()`: the steady-state number the memory tests compare.
    public static func settled() -> UInt64? {
        relievePressure()
        return current()
    }

    /// Bytes in live malloc allocations, all zones. Unlike `phys_footprint` it ignores freed memory that
    /// malloc keeps cached, so it shows leaks even while caches fill or drain.
    public static func mallocInUse() -> UInt64 {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return UInt64(stats.size_in_use)
    }

    /// Bytes as MB (2^20), the unit the budget table uses.
    public static func megabytes(_ bytes: UInt64) -> Double {
        Double(bytes) / 1_048_576
    }

    private static func vmInfo() -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }
}
