import Darwin
import Foundation
import Processes

/// Footprint of another process of this user (`proc_pid_rusage`, `ri_phys_footprint`). `claude` processes are
/// monitored, not capped (ADR 0012).
public enum ProcessFootprint {
    public static func of(pid: Int32) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }
}

/// One process group the app started, as the debug view shows it.
public struct ProcessGroupSummary: Sendable, Identifiable, Equatable {
    public var id: Int32 { pgid }
    public var entry: LedgerEntry
    public var pgid: Int32 { entry.pgid }
    /// Live members of the group (the leader and its children that stayed in the group).
    public var members: [Int32]
    public var footprint: UInt64
    public var age: TimeInterval

    /// Summaries for Ledger entries, from one pass over the process table.
    public static func summarize(_ entries: [LedgerEntry], now: Date = Date()) -> [ProcessGroupSummary] {
        let table = ProcessTable.userProcesses()
        return entries.map { e in
            let members = table.filter { $0.pgid == e.pgid && !$0.isZombie }.map(\.pid)
            let footprint = members.compactMap(ProcessFootprint.of).reduce(0, +)
            return ProcessGroupSummary(entry: e, members: members, footprint: footprint, age: now.timeIntervalSince(e.startTime))
        }
    }
}
