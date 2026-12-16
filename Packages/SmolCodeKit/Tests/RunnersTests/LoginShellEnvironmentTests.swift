import AppCore
import Foundation
import Processes
import Testing
@testable import Runners

// ADR 0171: children get the user's shell's environment when the app was opened from Finder or the Dock.

@Test func parsesOnlyThePATHBetweenTheMarkers() {
    let out = "Last login: today\nnvm: using 24\n__B__/a:/b c\n__E__ trailing prompt output"
    #expect(LoginShellEnvironment.parse(out, begin: "__B__", end: "__E__") == "/a:/b c")
    #expect(LoginShellEnvironment.parse("__B__/a", begin: "__B__", end: "__E__") == nil)
    #expect(LoginShellEnvironment.parse("/a__E__", begin: "__B__", end: "__E__") == nil)
    #expect(LoginShellEnvironment.parse("__B____E__", begin: "__B__", end: "__E__") == nil)
}

@Test func onlyLaunchdsBarePATHIsReplaced() {
    #expect(LoginShellEnvironment.needsShellPATH(["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]))
    #expect(LoginShellEnvironment.needsShellPATH([:]))
    #expect(!LoginShellEnvironment.needsShellPATH(["PATH": "/opt/homebrew/bin:/usr/bin:/bin"]))
}

@Test func bangCommandsSkipTheLoginShellOnceTheEnvironmentIsTheShells() {
    #expect(ShellCommandRunner.arguments("ls", loginShell: false) == ["-c", "ls"])
    #expect(ShellCommandRunner.arguments("ls", loginShell: true) == ["-l", "-c", "ls"])
}

private func supervisor(_ dir: URL) -> ProcessSupervisor {
    ProcessSupervisor(ledger: FileProcessLedger(directory: dir.appending(path: "support")), gracePeriod: .seconds(1), log: { _ in })
}

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "login-shell-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Test func anAppStartedFromAShellKeepsItsPATHAndSpawnsNothing() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let app = ["PATH": "/custom", "SHELL": "/nonexistent"]
    let env = await LoginShellResolver(supervisor: supervisor(dir), app: app).environment()
    #expect(env.values == app)
    #expect(env.note.hasPrefix("started from a shell"))
}

@Test func readsOnlyTheShellsPATH() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    // A login shell's profile that prints noise and exports variables, as `.zshrc` would.
    try "echo 'welcome banner'\nexport PATH=\"/from/profile:$PATH\"\nexport ANTHROPIC_API_KEY=x\n".write(to: dir.appending(path: ".profile"), atomically: true, encoding: .utf8)
    let app = ["SHELL": "/bin/sh", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": dir.path, "KEEP": "app"]
    let resolver = LoginShellResolver(supervisor: supervisor(dir), app: app)
    async let first = resolver.environment()
    async let second = resolver.environment()
    let (env, again) = await (first, second)
    #expect(env == again)
    #expect(env.note.hasPrefix("PATH from"), "\(env.note)")
    #expect(env.values["PATH"]?.hasPrefix("/from/profile:") == true)
    #expect(env.values["KEEP"] == "app")
    #expect(env.values["ANTHROPIC_API_KEY"] == nil)
    #expect(Set(env.values.keys) == Set(app.keys))
}

@Test func aShellThatHangsTimesOutAndFallsBack() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let shell = dir.appending(path: "hanging-shell")
    try "#!/bin/sh\nprintf 'Update oh-my-zsh? [Y/n] '\nsleep 30\n".write(to: shell, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
    let app = ["SHELL": shell.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    let started = ContinuousClock.now
    let env = await LoginShellResolver(supervisor: supervisor(dir), app: app, timeout: .seconds(1)).environment()
    #expect(ContinuousClock.now - started < .seconds(5))
    #expect(env.values == app)
    #expect(env.note.contains("timed out"))
}
