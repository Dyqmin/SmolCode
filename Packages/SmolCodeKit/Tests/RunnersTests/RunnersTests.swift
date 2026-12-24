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
    #expect(runner.capabilities == [.streamingDeltas, .nativeApprovals, .nativeComposer, .remoteControl, .appTools, .imageInput])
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
    // Rewind and edit (ADR 0059): the same Session, continued from an earlier line.
    #expect(HeadlessCommand(launch: .rewind(SessionID("abc"), at: "u4"), cwd: cwd).arguments
        == fixed + ["--resume", "abc", "--resume-session-at", "u4"])
    #expect(HeadlessCommand.environment == ["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING": "1", "CLAUDE_CODE_ENABLE_TODO_TOOLS": "1",
                                            "CLAUDE_CODE_SDK_MCP_TOOL_IDLE_TIMEOUT": "0"])
    #expect(FileRewind.arguments(session: SessionID("abc"), promptUUID: "p1") == ["-p", "--resume", "abc", "--rewind-files", "p1"])
    let id = SessionLaunch.newSession().sessionID.rawValue
    #expect(UUID(uuidString: id) != nil && id == id.lowercased())
}

@Test func fileCheckpointLookup() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "s.jsonl")
    try """
    {"type":"user","uuid":"p1","message":{"role":"user","content":"hi"}}
    {"type":"file-history-snapshot","messageId":"p1","snapshot":{"messageId":"p1","trackedFileBackups":{}},"isSnapshotUpdate":false}
    """.write(to: url, atomically: true, encoding: .utf8)
    #expect(FileRewind.hasCheckpoint(transcript: url, promptUUID: "p1"))
    #expect(!FileRewind.hasCheckpoint(transcript: url, promptUUID: "p2"))
}

@Test @MainActor func aRewindLaunchIsResumedAfterItsPrompt() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let runner = HeadlessRunner(launcher: InMemoryLauncher(), lock: try makeLock(dir))
    try await runner.start(.rewind(SessionID("abc"), at: "u4"), cwd: dir)
    // Not sent yet: a restart keeps the rewind.
    #expect(runner.nextLaunch == .rewind(SessionID("abc"), at: "u4"))
    await runner.shutdown()
}
