import AppCore
import Foundation
import Processes

/// Something that answers stream-json control requests: a Session's running `HeadlessRunner`, or an
/// `MCPHelperProcess` started on a click (ADR 0135).
@MainActor
public protocol MCPControlling: AnyObject {
    func request(_ subtype: String, _ fields: [String: JSONValue], timeout: Duration) async throws -> JSONValue
}

extension HeadlessRunner: MCPControlling {}

extension MCPControlling {
    /// `mcp_status`: every server the process knows, plugin servers and claude.ai connectors included.
    public func mcpStatus() async throws -> [MCPServerStatus] {
        MCPServerStatus.list(try await request("mcp_status", [:], timeout: .seconds(15)))
    }

    /// `mcp_status` until it has settled: nothing `pending`, and the same servers on two answers a second apart, at
    /// least `minimum` after the first ask, at most `limit`. "Nothing pending" alone isn't enough: a fresh process
    /// reports its plugin and config servers first and adds the claude.ai connectors about 2 s later (cli-facts).
    public func settledMCPStatus(minimum: Duration = .seconds(3), limit: Duration = .seconds(15)) async throws -> [MCPServerStatus] {
        let start = ContinuousClock.now
        var list = try await mcpStatus()
        while ContinuousClock.now - start < limit {
            try await Task.sleep(for: .seconds(1))
            let next = try await mcpStatus()
            let stable = Set(next.map(\.name)) == Set(list.map(\.name))
            list = next
            if stable, !list.contains(where: { $0.state == .pending }), ContinuousClock.now - start >= minimum { break }
        }
        return list
    }

    /// `mcp_authenticate` (hidden, cli-facts): starts a sign-in and returns the page to open in the browser.
    public func authenticateMCP(_ server: String) async throws -> MCPAuthStart {
        let reply = try await request("mcp_authenticate", ["serverName": .string(server)], timeout: .seconds(30))
        guard let start = MCPAuthStart(reply) else {
            throw RunnerError.controlFailed("mcp_authenticate", "no sign-in page in the answer")
        }
        return start
    }

    /// `mcp_reconnect`: after a claude.ai sign-in, or to retry a failed server.
    public func reconnectMCP(_ server: String) async throws {
        _ = try await request("mcp_reconnect", ["serverName": .string(server)], timeout: .seconds(30))
    }
}

/// A short-lived `claude -p` that answers MCP control requests for a folder when no Session process runs
/// there (ADR 0135). Started only by a click (Check, Sign in), never by viewing (principle 1); it sends no
/// prompt, so there is no model call and nothing is saved (`--no-session-persistence`). Spawned through the
/// supervisor (Marker, Ledger, process group) with the Account's environment.
@MainActor
public final class MCPHelperProcess: MCPControlling {
    nonisolated public static let arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                                   "--verbose", "--no-session-persistence"]

    private let connection: any HeadlessConnection
    private var waiters: [String: CheckedContinuation<JSONValue, Error>] = [:]
    private var readTask: Task<Void, Never>?
    private var exited = false

    init(connection: any HeadlessConnection) {
        self.connection = connection
        readTask = Task { [weak self] in
            for await line in connection.stdoutLines {
                guard case .controlResponse(let r) = HeadlessEvent(line: line), let id = r.requestID else { continue }
                self?.finish(id, r.subtype == "error" ? .failure(RunnerError.controlFailed("mcp", r.error ?? "error"))
                                                      : .success(r.response ?? .null))
            }
            self?.ended()
        }
    }

    public static func start(supervisor: ProcessSupervisor, executable: URL, cwd: URL,
                             environment: [String: String] = ProcessInfo.processInfo.environment,
                             accountEnvironment: [String: String] = [:]) async throws -> MCPHelperProcess {
        let request = SpawnRequest(executable: executable, arguments: arguments, environment: environment,
                                   addedEnvironment: accountEnvironment, workingDirectory: cwd,
                                   session: SessionID(UUID().uuidString.lowercased()), io: .pipes(stdin: .pipe))
        let process = try await supervisor.start(request)
        return MCPHelperProcess(connection: ProcessHeadlessConnection(process: process, supervisor: supervisor))
    }

    public func request(_ subtype: String, _ fields: [String: JSONValue], timeout: Duration) async throws -> JSONValue {
        guard !exited else { throw RunnerError.controlFailed(subtype, "the process exited") }
        let id = UUID().uuidString.lowercased()
        try await connection.write(try HeadlessInput.control(requestID: id, subtype: subtype, fields: fields).encodedLine())
        return try await withCheckedThrowingContinuation { continuation in
            waiters[id] = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                self?.finish(id, .failure(RunnerError.controlFailed(subtype, "no answer within \(timeout)")))
            }
        }
    }

    /// Closes stdin (the CLI exits) and stops the process group.
    public func stop() async {
        await connection.closeInput()
        await connection.terminate()
        _ = await connection.waitForExit()
        await readTask?.value
    }

    private func finish(_ id: String, _ result: Result<JSONValue, Error>) {
        waiters.removeValue(forKey: id)?.resume(with: result)
    }

    private func ended() {
        exited = true
        for id in Array(waiters.keys) { finish(id, .failure(RunnerError.controlFailed("mcp", "the process exited"))) }
    }
}

/// What the native MCP editor changes, done by the harness on its own config (ADR 0130); the app never edits a config itself
/// (principle 2). `arguments` is Claude Code's way: `claude mcp add-json / remove / logout`.
public enum MCPConfigCommand: Sendable, Equatable {
    case add(name: String, config: JSONValue, scope: MCPServer.Scope)
    case remove(name: String, scope: MCPServer.Scope)
    case logout(name: String)

    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var message: String
        public init(message: String) { self.message = message }
        public var description: String { message }
    }

    public var arguments: [String] {
        switch self {
        case .add(let name, let config, let scope):
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let json = (try? encoder.encode(config)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return ["mcp", "add-json", "--scope", scope.rawValue, "--", name, json]
        case .remove(let name, let scope): return ["mcp", "remove", "--scope", scope.rawValue, "--", name]
        case .logout(let name): return ["mcp", "logout", "--", name]
        }
    }

    /// Runs it in `cwd` (local and project scope belong to that folder). Throws with the CLI's own words.
    public func run(supervisor: ProcessSupervisor, executable: URL, cwd: URL,
                    environment: [String: String] = ProcessInfo.processInfo.environment,
                    accountEnvironment: [String: String] = [:], timeout: Duration = .seconds(30)) async throws -> String {
        try await Self.run(arguments, supervisor: supervisor, executable: executable, cwd: cwd, environment: environment,
                           addedEnvironment: accountEnvironment, timeout: timeout)
    }

    /// Runs a CLI's own config command and returns what it printed. Throws with its own words.
    static func run(_ arguments: [String], supervisor: ProcessSupervisor, executable: URL, cwd: URL, environment: [String: String],
                    addedEnvironment: [String: String], timeout: Duration = .seconds(30)) async throws -> String {
        let request = SpawnRequest(executable: executable, arguments: arguments, environment: environment,
                                   addedEnvironment: addedEnvironment, workingDirectory: cwd,
                                   session: SessionID(UUID().uuidString.lowercased()), io: .pipes(stdin: .nullDevice))
        let process = try await supervisor.start(request)
        let connection = ProcessHeadlessConnection(process: process, supervisor: supervisor)
        let watchdog = Task { try await Task.sleep(for: timeout); await connection.terminate() }
        defer { watchdog.cancel() }
        var out: [String] = []
        for await line in connection.stdoutLines { out.append(line) }
        let exit = await connection.waitForExit()
        let text = out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard exit.status == .exited(code: 0) else {
            let why = exit.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: why.isEmpty ? (text.isEmpty ? "\(executable.lastPathComponent) mcp failed" : text) : why)
        }
        return text
    }
}
