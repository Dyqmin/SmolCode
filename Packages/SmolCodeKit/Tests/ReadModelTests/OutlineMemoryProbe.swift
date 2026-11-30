import Darwin
import Foundation
import Testing
@testable import ReadModel

/// Opt-in probe (`OUTLINE_PROBE=<transcript path>`): footprint cost of building an outline of a real file.
struct OutlineMemoryProbe {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Double(info.phys_footprint) / 1_048_576
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OUTLINE_PROBE"] != nil))
    func probe() throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OUTLINE_PROBE"]!)
        let base = Self.footprintMB()
        var lines = 0
        let t0 = Date()
        try TranscriptFileReader(fileURL: url).forEachMetadata { _ in lines += 1 }
        malloc_zone_pressure_relief(nil, 0)
        let afterScanOnly = Self.footprintMB()
        var b = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: url).extendOutline(&b)
        malloc_zone_pressure_relief(nil, 0)
        let withRows = Self.footprintMB()
        let rowCount = b.rows.count
        b = TranscriptOutlineBuilder()
        malloc_zone_pressure_relief(nil, 0)
        let dropped = Self.footprintMB()
        print(String(format: "PROBE lines=%d rows=%d scan=%.2fs base=%.1f scanOnly=%.1f withRows=%.1f dropped=%.1f MB",
                     lines, rowCount, Date().timeIntervalSince(t0), base, afterScanOnly, withRows, dropped))
    }
}
