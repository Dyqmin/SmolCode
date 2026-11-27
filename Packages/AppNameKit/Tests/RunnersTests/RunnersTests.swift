import AppCore
import Foundation
import Testing
@testable import Runners

@MainActor
@Test func terminalRunnerAdvertisesOnlyTheTerminalCapability() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let runner = EmbeddedTerminalRunner(launcher: InMemoryTerminalLauncher(), lock: try makeLock(dir))
    #expect(runner.capabilities == .embeddedTerminal)
}

@MainActor
@Test func headlessRunnerHasTheNativeCapabilities() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let runner = HeadlessRunner(launcher: InMemoryLauncher(), lock: try makeLock(dir))
    #expect(runner.capabilities == [.streamingDeltas, .nativeApprovals, .nativeComposer])
}

@Test func headlessCommandLine() {
    let cwd = URL(fileURLWithPath: "/repo")
    let fixed = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                 "--include-partial-messages", "--permission-prompt-tool", "stdio"]
    #expect(HeadlessCommand(launch: .new(SessionID("abc")), cwd: cwd).arguments == fixed + ["--session-id", "abc"])
    #expect(HeadlessCommand(launch: .resume(SessionID("abc")), cwd: cwd).arguments == fixed + ["--resume", "abc"])
    // Forks (ADR 0039): the app picks the fork's ID; "Fork from Here" adds the hidden cut flag.
    #expect(HeadlessCommand(launch: .fork(SessionID("new"), from: SessionID("abc"), at: nil), cwd: cwd).arguments
        == fixed + ["--resume", "abc", "--fork-session", "--session-id", "new"])
    #expect(HeadlessCommand(launch: .fork(SessionID("new"), from: SessionID("abc"), at: "u9"), cwd: cwd).arguments
        == fixed + ["--resume", "abc", "--fork-session", "--session-id", "new", "--resume-session-at", "u9"])
    #expect(SessionLaunch.fork(SessionID("new"), from: SessionID("abc"), at: nil).sessionID == SessionID("new"))
    let id = SessionLaunch.newSession().sessionID.rawValue
    #expect(UUID(uuidString: id) != nil && id == id.lowercased())
}
