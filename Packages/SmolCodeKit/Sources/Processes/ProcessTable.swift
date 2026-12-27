import AppCore
import Darwin
import Foundation

/// A snapshot of one process from `sysctl(KERN_PROC)`.
public struct ProcessInfoSnapshot: Sendable, Hashable {
    public var pid: Int32
    public var pgid: Int32
    public var startTime: Date
    public var isZombie: Bool
}

/// A live process carrying the Marker.
public struct MarkedProcess: Sendable, Hashable {
    public var session: SessionID
    public var pid: Int32
    public var pgid: Int32
    public var startTime: Date
}

/// Read-only views of the process table: `sysctl(KERN_PROC_UID / KERN_PROC_PID)` and `KERN_PROCARGS2`.
public enum ProcessTable {
    /// Start times recorded in the Ledger are compared with this tolerance (they pass through `Date`).
    static let startTimeTolerance: TimeInterval = 0.001

    public static func info(pid: Int32) -> ProcessInfoSnapshot? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var proc = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &proc, &size, nil, 0) == 0, size > 0 else { return nil }
        return snapshot(proc)
    }

    /// The process is alive (not a zombie) and is the one that started at `startTime`.
    public static func isAlive(pid: Int32, startTime: Date) -> Bool {
        guard let info = info(pid: pid), !info.isZombie else { return false }
        return abs(info.startTime.timeIntervalSince(startTime)) < startTimeTolerance
    }

    /// The processes that have the file open, found without opening it. Slow: about 125 ms with 1,000 processes running, so never on
    /// the main thread or for each write.
    public static func holders(of file: URL) -> [Int32] {
        var pids = [Int32](repeating: 0, count: 64)
        let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, file.path, 0, &pids, Int32(pids.count * MemoryLayout<Int32>.stride))
        return pids.prefix(max(0, Int(bytes)) / MemoryLayout<Int32>.stride).filter { $0 > 0 }
    }

    /// The current user's processes. (Other users' environments aren't readable anyway.)
    public static func userProcesses() -> [ProcessInfoSnapshot] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        for _ in 0..<5 {
            var size = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0 else { return [] }
            let capacity = size / MemoryLayout<kinfo_proc>.stride + 16
            var procs = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
            size = capacity * MemoryLayout<kinfo_proc>.stride
            if sysctl(&mib, UInt32(mib.count), &procs, &size, nil, 0) == 0 {
                return procs.prefix(size / MemoryLayout<kinfo_proc>.stride).map(snapshot)
            }
            if errno != ENOMEM { return [] }
        }
        return []
    }

    /// The environment the process was exec'd with (`KERN_PROCARGS2`). Nil if unreadable (zombie, other
    /// user, restricted process).
    public static func environment(pid: Int32) -> [String: String]? {
        withArgsBuffer { environment(pid: pid, buffer: $0) }
    }

    /// Every live process of this user carrying the Marker (`AppIdentity.sessionMarkerEnvironmentKey`, or
    /// a legacy one from an earlier build: ADR 0080).
    ///
    /// Limitation (macOS 27.2): `KERN_PROCARGS2` returns no environment for processes running a binary from
    /// a SIP-protected system path (`/bin/sh`, `/bin/sleep`, `/usr/bin/perl`, …), so those are never found
    /// here even when they carry the Marker. See docs/architecture/process-lifecycle.md, "Audit".
    public static func markedProcesses() -> [MarkedProcess] {
        let keys = AppIdentity.allSessionMarkerEnvironmentKeys
        let me = getpid()
        return withArgsBuffer { buffer in
            userProcesses().compactMap { info in
                guard info.pid != me, info.pid > 0, !info.isZombie,
                      let env = environment(pid: info.pid, buffer: buffer),
                      let value = keys.lazy.compactMap({ env[$0] }).first else { return nil }
                return MarkedProcess(session: SessionID(value), pid: info.pid, pgid: info.pgid,
                                     startTime: info.startTime)
            }
        }
    }

    // MARK: - Internals

    private static func snapshot(_ proc: kinfo_proc) -> ProcessInfoSnapshot {
        let tv = proc.kp_proc.p_un.__p_starttime
        let start = Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
        return ProcessInfoSnapshot(pid: proc.kp_proc.p_pid, pgid: proc.kp_eproc.e_pgid, startTime: start,
                                   isZombie: proc.kp_proc.p_stat == SZOMB)
    }

    private static let argMax: Int = {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctl(&mib, 2, &value, &size, nil, 0) == 0 ? Int(value) : 1 << 20
    }()

    /// One uninitialized `KERN_ARGMAX`-sized buffer, reused for every process of a scan.
    private static func withArgsBuffer<T>(_ body: (UnsafeMutableRawBufferPointer) -> T) -> T {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: argMax, alignment: 8)
        defer { buffer.deallocate() }
        return body(buffer)
    }

    private static func environment(pid: Int32, buffer: UnsafeMutableRawBufferPointer) -> [String: String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        guard sysctl(&mib, 3, buffer.baseAddress, &size, nil, 0) == 0 else { return nil }
        return parseProcArgs2(Array(UnsafeRawBufferPointer(rebasing: buffer[..<size])))?.environment
    }

    /// Layout: `int32 argc`, exec path, NUL padding, `argc` argument strings, environment strings, an empty
    /// string, then "apple" strings.
    static func parseProcArgs2(_ buffer: [UInt8]) -> (arguments: [String], environment: [String: String])? {
        guard buffer.count >= 4 else { return nil }
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var index = 4
        func nextString() -> String? {
            guard index < buffer.count else { return nil }
            let end = buffer[index...].firstIndex(of: 0) ?? buffer.count
            let string = String(decoding: buffer[index..<end], as: UTF8.self)
            index = end + 1
            return string
        }
        _ = nextString() // exec path
        while index < buffer.count, buffer[index] == 0 { index += 1 }
        var arguments: [String] = []
        for _ in 0..<argc {
            guard let arg = nextString() else { return nil }
            arguments.append(arg)
        }
        var environment: [String: String] = [:]
        while let pair = nextString(), !pair.isEmpty {
            guard let eq = pair.firstIndex(of: "=") else { continue }
            environment[String(pair[..<eq])] = String(pair[pair.index(after: eq)...])
        }
        return (arguments, environment)
    }
}
