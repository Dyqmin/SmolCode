import AppCore
import Darwin
import Foundation
import Synchronization
import Testing
@testable import Processes

/// Collects everything the child writes to its PTY.
final class PTYOutput: Sendable {
    private let state = Mutex<(bytes: [UInt8], ended: Bool)>(([], false))
    var text: String { state.withLock { String(decoding: $0.bytes, as: UTF8.self) } }
    var ended: Bool { state.withLock { $0.ended } }

    init(_ master: PseudoTerminal) {
        master.startReading { chunk in
            self.state.withLock { $0.bytes += chunk }
        } onEnd: {
            self.state.withLock { $0.ended = true }
        }
    }
}

// PTY spawns reuse the suite's helpers (copied bash and sleep, unique Marker, cleanup).
extension ProcessLifecycleTests {
    func ptyRequest(_ executable: URL, columns: UInt16 = 80, rows: UInt16 = 24) -> SpawnRequest {
        var r = request(executable)
        r.io = .pty(columns: columns, rows: rows)
        return r
    }

    func master(_ process: SpawnedProcess) throws -> PseudoTerminal {
        guard case .pty(let master) = process.io else { throw SpawnError(operation: "pty expected", code: EINVAL) }
        return master
    }

    @Test func ptyEchoesReadsInputAndReportsWindowSize() async throws {
        try await withCleanup {
            let sup = supervisor()
            let exe = try script("""
                echo "hello $\(AppIdentity.sessionMarkerEnvironmentKey)"
                [ -t 0 ] && [ -t 1 ] && [ -t 2 ] && echo "all-tty"
                stty size
                IFS= read -r line
                echo "got:$line"
                IFS= read -r line
                stty size
                """)
            let process = try await sup.start(ptyRequest(exe, columns: 100, rows: 30))
            let master = try master(process)
            let out = PTYOutput(master)
            #expect(process.pgid == process.pid)
            #expect(process.pgid != getpgrp())
            #expect(try await FileProcessLedger(directory: dir).entries() == [process.entry])

            #expect(await eventually { out.text.contains("30 100") })
            #expect(out.text.contains("hello \(session.rawValue)"))
            #expect(out.text.contains("all-tty"))
            #expect(master.windowSize! == (100, 30))

            try master.write(Array("abc\n".utf8))
            #expect(await eventually { out.text.contains("got:abc") })
            try master.resize(columns: 132, rows: 40)
            try master.write(Array("\n".utf8))
            #expect(await eventually { out.text.contains("40 132") })
            #expect(await process.waitForExit() == .exited(code: 0))
            #expect(await eventually { out.ended && master.isClosed })
            #expect(await eventually { await sup.runningSessions.isEmpty })
            #expect(try await FileProcessLedger(directory: dir).entries().isEmpty)
        }
    }

    @Test func ptyChildIsSessionLeaderWithControllingTerminal() async throws {
        try await withCleanup {
            let sup = supervisor()
            let exe = try script("""
                echo "sid=$(ps -o sess= -p $$ | tr -d ' ') pgid=$(ps -o pgid= -p $$ | tr -d ' ') pid=$$"
                tty
                """)
            let process = try await sup.start(ptyRequest(exe))
            let out = PTYOutput(try master(process))
            #expect(await process.waitForExit() == .exited(code: 0))
            #expect(await eventually { out.ended })
            #expect(out.text.contains("pgid=\(process.pid) pid=\(process.pid)"))
            #expect(out.text.contains("/dev/ttys"))
        }
    }

    @Test func ptyGroupStopLeavesNoMarkedProcesses() async throws {
        try await withCleanup {
            let sup = supervisor()
            let process = try await sup.start(ptyRequest(try script("sleep 60 & sleep 60 & wait")))
            _ = PTYOutput(try master(process))
            #expect(await eventually { marked().count == 3 })
            #expect(marked().allSatisfy { $0.pgid == process.pgid })
            let status = await sup.stop(session)
            #expect(status == .signaled(signal: SIGTERM))
            #expect(marked().isEmpty)
            #expect(try await FileProcessLedger(directory: dir).entries().isEmpty)
        }
    }

    @Test func closingTheMasterHangsUpTheChild() async throws {
        try await withCleanup {
            let sup = supervisor()
            let process = try await sup.start(ptyRequest(try script("echo ready\nsleep 60")))
            let master = try master(process)
            let out = PTYOutput(master)
            #expect(await eventually { out.text.contains("ready") })
            master.close()
            #expect(await process.waitForExit() == .signaled(signal: SIGHUP))
            #expect(await eventually { out.ended })
            #expect(await eventually { marked().isEmpty })
            #expect(throws: SpawnError.self) { try master.write([0x61]) }
        }
    }

    @Test func ptySpawnRejectsAMissingExecutable() async throws {
        try await withCleanup {
            #expect(throws: SpawnError.self) {
                try PosixSpawner().spawn(ptyRequest(dir.appendingPathComponent("missing")))
            }
        }
    }
}
