import AppCore
import Darwin
import Foundation
import Testing
@testable import Processes

// Every test uses a fake `claude` shell script and a unique Session ID (the Marker value), and finally
// SIGKILLs anything still carrying that Marker. The real `claude` is never spawned.
//
// The script runs on copies of /bin/bash and /bin/sleep in the temp dir: macOS hides the environment of
// binaries run from SIP-protected paths, so the audit couldn't see the Marker on /bin/sh or /bin/sleep.

@Test func ledgerEntryRoundTripsThroughJSON() throws {
    let entry = LedgerEntry(session: SessionID("s"), pgid: 42, pid: 42, startTime: Date(timeIntervalSince1970: 0))
    let decoded = try JSONDecoder().decode(LedgerEntry.self, from: JSONEncoder().encode(entry))
    #expect(decoded == entry)
}

@Test func childEnvironmentStripsClaudeCodeVariablesAndAddsMarker() {
    let base = ["CLAUDECODE": "1", "CLAUDE_CODE_CHILD_SESSION": "1", "CLAUDE_CODE_SESSION_ID": "x",
                "CLAUDE_PID": "9", "CLAUDE_EFFORT": "high", "AI_AGENT": "claude", "PATH": "/bin",
                "CLAUDE_CONFIG_DIR": "/tmp/c"]
    let env = SpawnEnvironment.child(of: base, session: SessionID("abc"))
    // The inherited config folder goes too: the Account picks it (ADR 0109).
    #expect(env == ["PATH": "/bin", AppIdentity.sessionMarkerEnvironmentKey: "abc"])
}

@Test func accountConfigFolderReplacesTheInheritedOne() {
    let env = SpawnEnvironment.child(of: ["CLAUDE_CONFIG_DIR": "/shell/one", "PATH": "/bin"], session: SessionID("abc"),
                                     added: ClaudeConfigFolder(path: "/Users/me/.claude-work").environment)
    #expect(env == ["PATH": "/bin", "CLAUDE_CONFIG_DIR": "/Users/me/.claude-work", AppIdentity.sessionMarkerEnvironmentKey: "abc"])
    let defaultAccount = SpawnEnvironment.child(of: ["CLAUDE_CONFIG_DIR": "/shell/one"], session: SessionID("abc"),
                                                added: ClaudeConfigFolder.default.environment)
    #expect(defaultAccount["CLAUDE_CONFIG_DIR"] == nil)
}

@Test func addedEnvironmentSurvivesScrubbing() {
    let env = SpawnEnvironment.child(of: ["CLAUDE_CODE_X": "1", "PATH": "/bin"], session: SessionID("abc"),
                                     added: ["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING": "1"])
    #expect(env == ["PATH": "/bin", "CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING": "1", AppIdentity.sessionMarkerEnvironmentKey: "abc"])
}

@Test func procArgs2Parsing() throws {
    var buffer: [UInt8] = []
    withUnsafeBytes(of: Int32(2).littleEndian) { buffer += $0 }
    for s in ["/bin/sh", "", "", "sh", "-c", "A=1", "B=x=y", "", "apple=1"] { buffer += Array(s.utf8) + [0] }
    let parsed = try #require(ProcessTable.parseProcArgs2(buffer))
    #expect(parsed.arguments == ["sh", "-c"])
    #expect(parsed.environment == ["A": "1", "B": "x=y"])
}

@Suite(.serialized) struct ProcessLifecycleTests {
    let dir: URL
    let session = SessionID("processes-test-\(UUID().uuidString)")

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ProcessesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for tool in ["bash", "sleep"] {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/\(tool)"),
                                             to: dir.appendingPathComponent(tool))
        }
    }

    // MARK: Helpers

    /// The fake `claude`: runs on the copied bash, and `sleep` resolves to the copied sleep (see `request`).
    func script(_ body: String, name: String = "claude") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try "#!\(dir.path)/bash\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
        return url
    }

    func request(_ executable: URL, _ args: [String] = [], session: SessionID? = nil,
                 env: [String: String] = ProcessInfo.processInfo.environment,
                 stdin: StandardInput = .nullDevice) -> SpawnRequest {
        var env = env
        env["PATH"] = dir.path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        return SpawnRequest(executable: executable, arguments: args, environment: env, workingDirectory: dir,
                     session: session ?? self.session, io: .pipes(stdin: stdin))
    }

    func supervisor(ledgerDir: URL? = nil, grace: Duration = .seconds(2)) -> ProcessSupervisor {
        ProcessSupervisor(ledger: FileProcessLedger(directory: ledgerDir ?? dir), gracePeriod: grace, log: { _ in })
    }

    func marked(_ session: SessionID? = nil) -> [MarkedProcess] {
        let s = session ?? self.session
        return ProcessTable.markedProcesses().filter { $0.session == s }
    }

    func eventually(_ timeout: Duration = .seconds(5), _ condition: () async throws -> Bool) async rethrows -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return try await condition()
    }

    /// Runs `body`, then SIGKILLs every process still carrying this test's Marker (pass or fail).
    func withCleanup(_ body: () async throws -> Void) async throws {
        defer {
            for p in ProcessTable.markedProcesses() where p.session.rawValue.hasPrefix(session.rawValue) {
                kill(p.pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: dir)
        }
        try await body()
    }

    // MARK: Tests

    @Test func childGetsScrubbedEnvironmentAndMarker() async throws {
        try await withCleanup {
            let out = dir.appendingPathComponent("env.txt")
            var env = ProcessInfo.processInfo.environment
            env.merge(["CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_PID": "1",
                       "CLAUDE_EFFORT": "max", "AI_AGENT": "x", "KEEP_ME": "yes"]) { $1 }
            let sup = supervisor()
            let process = try await sup.start(request(try script("env > \"$1\""), [out.path], env: env))
            #expect(await process.waitForExit() == .exited(code: 0))
            let lines = Set(try String(contentsOf: out, encoding: .utf8).split(separator: "\n").map(String.init))
            #expect(lines.contains("\(AppIdentity.sessionMarkerEnvironmentKey)=\(session.rawValue)"))
            #expect(lines.contains("KEEP_ME=yes"))
            let names = lines.compactMap { $0.split(separator: "=").first.map(String.init) }
            #expect(!names.contains { SpawnEnvironment.isStripped($0) })
        }
    }

    @Test func stdinAndStdoutArePipes() async throws {
        try await withCleanup {
            let sup = supervisor()
            let process = try await sup.start(request(try script("cat; echo err >&2"), stdin: .pipe))
            guard case let .pipes(stdin?, stdout, stderr) = process.io else { Issue.record("no stdin pipe"); return }
            try stdin.write(contentsOf: Data("hello".utf8))
            try stdin.close()
            #expect(try stdout.readToEnd() == Data("hello".utf8))
            #expect(try stderr.readToEnd() == Data("err\n".utf8))
            #expect(await process.waitForExit() == .exited(code: 0))
        }
    }

    @Test func spawnUsesOwnProcessGroupAndLedger() async throws {
        try await withCleanup {
            let ledger = FileProcessLedger(directory: dir)
            let sup = ProcessSupervisor(ledger: ledger, log: { _ in })
            let process = try await sup.start(request(try script("sleep 60 & sleep 60 & wait")))
            #expect(process.pgid == process.pid)
            #expect(process.pgid != getpgrp())
            // The Ledger is on disk: a fresh instance reads the entry back.
            let reread = try await FileProcessLedger(directory: dir).entries()
            #expect(reread == [process.entry])
            #expect(ProcessTable.isAlive(pid: process.pid, startTime: process.entry.startTime))
            #expect(await eventually { marked().count == 3 })
            #expect(marked().allSatisfy { $0.pgid == process.pgid })

            let status = await sup.stop(session)
            #expect(status == .signaled(signal: SIGTERM))
            #expect(marked().isEmpty)
            #expect(killpg(process.pgid, 0) == -1 && errno == ESRCH)
            #expect(try await FileProcessLedger(directory: dir).entries().isEmpty)
            #expect(await sup.runningSessions.isEmpty)
        }
    }

    @Test func sigtermIgnoringGroupGetsSigkilled() async throws {
        try await withCleanup {
            let sup = supervisor(grace: .milliseconds(300))
            _ = try await sup.start(request(try script("trap '' TERM\nsleep 60 & sleep 60 & wait")))
            #expect(await eventually { marked().count == 3 })
            let started = ContinuousClock.now
            let status = await sup.stop(session)
            #expect(ContinuousClock.now - started >= .milliseconds(300))
            #expect(status == .signaled(signal: SIGKILL))
            #expect(marked().isEmpty)
            #expect(try await FileProcessLedger(directory: dir).entries().isEmpty)
        }
    }

    @Test func naturalExitKillsLeftoverChildrenAndClearsLedger() async throws {
        try await withCleanup {
            let sup = supervisor()
            let process = try await sup.start(request(try script("sleep 60 &\nexit 3")))
            #expect(await process.waitForExit() == .exited(code: 3))
            #expect(await eventually { await sup.runningSessions.isEmpty })
            #expect(marked().isEmpty)
            #expect(try await FileProcessLedger(directory: dir).entries().isEmpty)
        }
    }

    @Test func auditKillsMarkedProcessesMissingFromLedger() async throws {
        try await withCleanup {
            // Spawned without a supervisor: marked, but in no Ledger.
            let leaked = try PosixSpawner().spawn(request(try script("sleep 60 & sleep 60 & wait")))
            #expect(await eventually { marked().count == 3 })
            let sup = supervisor()
            let prefix = session.rawValue
            let leaks = try await sup.audit(scope: { $0.rawValue == prefix })
            #expect(leaks.count == 3)
            #expect(Set(leaks.map(\.pid)).contains(leaked.pid))
            #expect(marked().isEmpty)
            _ = await leaked.waitForExit()
        }
    }

    @Test func auditLeavesLedgeredSessionsAlone() async throws {
        try await withCleanup {
            let sup = supervisor()
            _ = try await sup.start(request(try script("sleep 60 & wait")))
            #expect(await eventually { marked().count == 2 })
            let prefix = session.rawValue
            #expect(try await sup.audit(scope: { $0.rawValue == prefix }).isEmpty)
            #expect(marked().count == 2)
            await sup.stop(session)
            #expect(marked().isEmpty)
        }
    }

    @Test func reaperKillsOrphansLeftByACrash() async throws {
        try await withCleanup {
            // "Crashed" app: spawned and recorded, never stopped.
            let crashed = supervisor()
            let process = try await crashed.start(request(try script("sleep 60 & sleep 60 & wait")))
            #expect(await eventually { marked().count == 3 })

            // Relaunch: a fresh Ledger and supervisor from the same file.
            let relaunched = supervisor()
            let report = try await relaunched.reapOnLaunch()
            #expect(report.killed == [process.entry])
            #expect(report.skipped.isEmpty)
            #expect(await eventually { marked().isEmpty })
            #expect(try await FileProcessLedger(directory: dir).entries().isEmpty)
            let prefix = session.rawValue
            #expect(try await relaunched.audit(scope: { $0.rawValue == prefix }).isEmpty)
        }
    }

    @Test func reaperSkipsEntryWhoseStartTimeDoesNotMatch() async throws {
        try await withCleanup {
            let owner = supervisor()
            let process = try await owner.start(request(try script("sleep 60 & wait")))
            #expect(await eventually { marked().count == 2 })

            // A stale entry with the same pid but another start time: the pid was "reused".
            let staleDir = dir.appendingPathComponent("stale")
            var stale = process.entry
            stale.startTime = stale.startTime.addingTimeInterval(-100)
            try await FileProcessLedger(directory: staleDir).record(stale)

            let relaunched = supervisor(ledgerDir: staleDir)
            let report = try await relaunched.reapOnLaunch()
            #expect(report.killed.isEmpty)
            #expect(report.skipped == [stale])
            #expect(ProcessTable.isAlive(pid: process.pid, startTime: process.entry.startTime))
            #expect(marked().count == 2)
            #expect(try await FileProcessLedger(directory: staleDir).entries().isEmpty)

            await owner.stop(session)
            #expect(marked().isEmpty)
        }
    }

    @Test func startingTheSameSessionTwiceThrows() async throws {
        try await withCleanup {
            let sup = supervisor()
            let exe = try script("sleep 60")
            _ = try await sup.start(request(exe))
            await #expect(throws: ProcessSupervisor.AlreadyRunning.self) { try await sup.start(request(exe)) }
            await sup.stop(session)
            #expect(marked().isEmpty)
        }
    }
}

/// Login and provider variables reach children as they would from the terminal (ADR 0109); other
/// `CLAUDE_CODE_*` variables are still stripped.
@Test func credentialVariablesPassThrough() {
    let base = ["CLAUDE_CODE_OAUTH_TOKEN": "t", "CLAUDE_CODE_USE_BEDROCK": "1", "CLAUDE_CODE_USE_VERTEX": "1",
                "ANTHROPIC_API_KEY": "k", "CLAUDE_CODE_SESSION_ID": "x"]
    let env = SpawnEnvironment.child(of: base, session: SessionID("abc"))
    #expect(env == ["CLAUDE_CODE_OAUTH_TOKEN": "t", "CLAUDE_CODE_USE_BEDROCK": "1", "CLAUDE_CODE_USE_VERTEX": "1",
                    "ANTHROPIC_API_KEY": "k", AppIdentity.sessionMarkerEnvironmentKey: "abc"])
}

/// Codex's lock files say who has a thread this way (ADR 0231).
@Test func holdersAreTheProcessesWithTheFileOpen() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "held-\(UUID().uuidString).lock")
    try Data().write(to: file)
    #expect(ProcessTable.holders(of: file).isEmpty)
    let handle = try FileHandle(forReadingFrom: file)
    #expect(ProcessTable.holders(of: file) == [getpid()])
    try handle.close()
    #expect(ProcessTable.holders(of: file).isEmpty)
}
