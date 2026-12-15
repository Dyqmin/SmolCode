// rusage PID: the process's CPU time so far (ns), instructions, cycles, cycles on performance cores and energy (nJ),
// from proc_pid_rusage (RUSAGE_INFO_V6). Instructions and energy count the work done; CPU time also counts how fast
// the core ran it, and macOS moves light work to efficiency cores, where the same work takes longer: a change that
// does less shows as much less energy but only a little less CPU time.
import Darwin

guard CommandLine.arguments.count > 1, let pid = Int32(CommandLine.arguments[1]) else {
    print("usage: rusage PID")
    exit(2)
}
var info = rusage_info_v6()
let status = withUnsafeMutablePointer(to: &info) { p in
    p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
}
guard status == 0 else { exit(1) }
var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
let ns = (info.ri_user_time + info.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)
print(ns, info.ri_instructions, info.ri_cycles, info.ri_pcycles, info.ri_energy_nj)
