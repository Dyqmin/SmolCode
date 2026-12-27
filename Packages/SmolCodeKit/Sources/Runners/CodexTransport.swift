import AppCore
import Foundation
import Processes

/// Starts `codex app-server` for one Session. Injectable, so tests need no Codex.
public protocol CodexLaunching: Sendable {
    func launch(session: SessionID, cwd: URL) async throws -> any HeadlessConnection
}

/// Spawns it through `ProcessSupervisor` (process group, Marker, Ledger), like every child.
public struct SupervisedCodexLauncher: CodexLaunching {
    public var supervisor: ProcessSupervisor
    public var executable: URL
    public var environment: [String: String]
    /// Codex's folder (`CODEX_HOME`): the one the app reads, whatever the shell's environment says.
    public var home: URL?

    public init(supervisor: ProcessSupervisor, executable: URL, environment: [String: String], home: URL?) {
        self.supervisor = supervisor
        self.executable = executable
        self.environment = environment
        self.home = home
    }

    public func launch(session: SessionID, cwd: URL) async throws -> any HeadlessConnection {
        let process = try await supervisor.start(SpawnRequest(
            executable: executable, arguments: ["app-server"], environment: environment, addedEnvironment: home.map { ["CODEX_HOME": $0.path] } ?? [:],
            workingDirectory: cwd, session: session, io: .pipes(stdin: .pipe)))
        return ProcessHeadlessConnection(process: process, supervisor: supervisor)
    }
}

/// Codex's answer to a request was an error, or none came.
public struct CodexError: Error, Sendable, Equatable, CustomStringConvertible {
    public var method: String
    public var message: String

    public init(method: String, message: String) {
        self.method = method
        self.message = message
    }

    public var description: String {
        // Codex lets one process write a thread at a time (its thread writer locks).
        message.contains("already has an active writer") ? "it's open in another Codex. Close it there first." : "\(message) (\(method))"
    }

    /// The turn a message was meant to join is over (codex-facts, "app-server").
    var saysNoActiveTurn: Bool { message.contains("no active turn") || message.contains("expected active turn") }
}
