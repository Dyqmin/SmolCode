import AppCore
import Foundation
import Processes
import Testing
@testable import Runners

struct ShellCommandRunnerTests {
    @Test func interactiveProgramsAreTurnedAway() {
        #expect(ShellCommandRunner.needsTerminal("vim README.md") != nil)
        #expect(ShellCommandRunner.needsTerminal("EDITOR=x /usr/bin/less file") != nil)
        #expect(ShellCommandRunner.needsTerminal("sudo ls") != nil)
        #expect(ShellCommandRunner.needsTerminal("git status") == nil)
        #expect(ShellCommandRunner.needsTerminal("echo vim") == nil)
    }

    @Test func splitUTF8WaitsForTheRestOfACharacter() {
        var d = UTF8Chunks()
        let bytes = Array("zażółć".utf8)
        #expect(d.append(Data(bytes[0..<3])) == "za")  // "ż" is cut after its first byte
        #expect(d.append(Data(bytes[3...])) == "żółć")
        #expect(d.flush() == nil)
    }

    @Test func runsInTheFolderStreamsBothStreamsAndReportsTheExit() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "shell-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: dir.appending(path: "ledger")),
                                           gracePeriod: .seconds(1), log: { _ in })
        var env = ProcessInfo.processInfo.environment
        env["SHELL"] = "/bin/sh"  // no login files in tests
        let events = try await ShellCommandRunner.start("pwd; echo oops >&2; test -t 0 || echo no-tty; echo $PAGER; exit 4",
                                                        cwd: dir, id: ShellCommandRunner.processID(),
                                                        supervisor: supervisor, environment: env)
        var out = "", err = ""
        var exit: Processes.ExitStatus?
        for await e in events {
            switch e {
            case .stdout(let s): out += s
            case .stderr(let s): err += s
            case .exited(let s): exit = s
            }
        }
        #expect(out.contains(dir.lastPathComponent) && out.contains("no-tty") && out.contains("cat"))
        #expect(err == "oops\n")
        #expect(exit == .exited(code: 4))
    }

    @Test func stopEndsTheCommandAndWhatItStarted() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "shell-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: dir.appending(path: "ledger")),
                                           gracePeriod: .seconds(1), log: { _ in })
        var env = ProcessInfo.processInfo.environment
        env["SHELL"] = "/bin/sh"
        let id = ShellCommandRunner.processID()
        let events = try await ShellCommandRunner.start("sleep 30 & sleep 30; echo never", cwd: dir, id: id,
                                                        supervisor: supervisor, environment: env)
        let stopper = Task { try? await Task.sleep(for: .milliseconds(300)); await supervisor.stop(id) }
        var exit: Processes.ExitStatus?
        var out = ""
        for await e in events {
            if case .exited(let s) = e { exit = s }
            if case .stdout(let s) = e { out += s }
        }
        await stopper.value
        #expect(exit != Processes.ExitStatus.exited(code: 0) && !out.contains("never"))
        #expect(await supervisor.runningSessions.isEmpty)
    }

    @Test func theFolderACommandEndsInIsWrittenAndItsStatusKept() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "shell-\(UUID())")
        try FileManager.default.createDirectory(at: dir.appending(path: "sub dir"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: dir.appending(path: "ledger")),
                                           gracePeriod: .seconds(1), log: { _ in })
        var env = ProcessInfo.processInfo.environment
        env["SHELL"] = "/bin/sh"
        let pwdFile = dir.appending(path: "it's pwd")
        let events = try await ShellCommandRunner.start("cd 'sub dir' && false", cwd: dir, id: ShellCommandRunner.processID(),
                                                        supervisor: supervisor, environment: env, pwdFile: pwdFile)
        var exit: Processes.ExitStatus?
        for await e in events { if case .exited(let s) = e { exit = s } }
        #expect(exit == .exited(code: 1))
        let ended = try String(contentsOf: pwdFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(ended.hasSuffix("/sub dir"))
    }

    @Test func trackingKnowsItsShells() {
        let f = URL(fileURLWithPath: "/tmp/p")
        #expect(ShellCommandRunner.tracking("ls", shell: "/bin/zsh", pwdFile: f)?.contains("$?") == true)
        #expect(ShellCommandRunner.tracking("ls", shell: "/opt/homebrew/bin/fish", pwdFile: f)?.contains("$status") == true)
        #expect(ShellCommandRunner.tracking("ls", shell: "/usr/local/bin/nu", pwdFile: f) == nil)
    }
}
