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
    let id = SessionLaunch.newSession().sessionID.rawValue
    #expect(UUID(uuidString: id) != nil && id == id.lowercased())
}
