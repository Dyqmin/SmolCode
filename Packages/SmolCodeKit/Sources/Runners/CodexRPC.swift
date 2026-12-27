import AppCore
import Foundation

/// JSON-RPC with one `codex app-server`: a message per line, requests answered in any order (codex-facts, "app-server"). Used by a
/// Session's Runner and by `CodexHelper`; whoever owns it reads the lines and hands them to `receive`.
@MainActor
final class CodexRPC {
    /// What Codex sends by itself.
    enum Message {
        /// It waits for an answer with this ID.
        case request(String, id: JSONValue, JSONValue)
        case notification(String, JSONValue)
    }

    let connection: any HeadlessConnection
    private var nextID = 0
    private var waiters: [Int: (method: String, continuation: CheckedContinuation<JSONValue, any Error>)] = [:]
    private var isClosed = false

    init(_ connection: any HeadlessConnection) { self.connection = connection }

    /// The first request of every connection.
    func initialize() async throws {
        _ = try await request("initialize", [
            "clientInfo": ["name": .string(AppIdentity.name.lowercased()), "title": .string(AppIdentity.name), "version": "0"],
            "capabilities": ["experimentalApi": true]])
        try await write(["method": "initialized"])
    }

    func write(_ message: JSONValue) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try await connection.write(String(decoding: try encoder.encode(message), as: UTF8.self))
    }

    func request(_ method: String, _ params: [String: JSONValue], timeout: Duration = .seconds(30)) async throws -> JSONValue {
        guard !isClosed else { throw CodexError(method: method, message: "codex exited") }
        nextID += 1
        let id = nextID
        return try await withCheckedThrowingContinuation { continuation in
            waiters[id] = (method, continuation)
            Task { [weak self] in
                do { try await self?.write(["id": .number(Double(id)), "method": .string(method), "params": .object(params)]) } catch {
                    self?.finish(id, .failure(error))
                }
            }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.finish(id, .failure(CodexError(method: method, message: "no answer within \(timeout)")))
            }
        }
    }

    private func finish(_ id: Int, _ result: Result<JSONValue, any Error>) {
        waiters.removeValue(forKey: id)?.continuation.resume(with: result)
    }

    /// Takes a line. Answers go to their requests; what Codex sends by itself is returned.
    func receive(_ line: String) -> Message? {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else { return nil }
        let params = message["params"] ?? .null
        switch (message["method"]?.stringValue, message["id"]) {
        case (let method?, let id?): return .request(method, id: id, params)
        case (let method?, nil): return .notification(method, params)
        case (nil, let id?):
            guard let n = id.doubleValue.map({ Int($0) }), let method = waiters[n]?.method else { return nil }
            if let error = message["error"] {
                finish(n, .failure(CodexError(method: method, message: error["message"]?.stringValue ?? "error")))
            } else {
                finish(n, .success(message["result"] ?? .null))
            }
        default: break
        }
        return nil
    }

    /// The process is gone: nothing is answered any more.
    func close() {
        isClosed = true
        for (id, waiter) in waiters { finish(id, .failure(CodexError(method: waiter.method, message: "codex exited"))) }
    }
}

/// A `codex app-server` without a Session, for what the user asks outside one: plan usage, signing in, MCP servers. It makes no thread
/// by itself, so nothing is saved. Whoever starts one stops it.
@MainActor
public final class CodexHelper {
    /// What Codex reports by itself, by method.
    public let notifications: AsyncStream<(method: String, params: JSONValue)>
    private let rpc: CodexRPC
    private var readTask: Task<Void, Never>?

    private init(_ connection: any HeadlessConnection) {
        rpc = CodexRPC(connection)
        let (stream, notes) = AsyncStream.makeStream(of: (method: String, params: JSONValue).self)
        notifications = stream
        readTask = Task { [rpc] in
            for await line in rpc.connection.stdoutLines {
                switch rpc.receive(line) {
                case .notification(let method, let params): notes.yield((method, params))
                // Nobody is there to answer.
                case .request(_, let id, _): try? await rpc.write(["id": id, "error": ["code": -32601, "message": "not supported"]])
                case nil: break
                }
            }
            rpc.close()
            notes.finish()
        }
    }

    public static func start(_ launcher: any CodexLaunching, cwd: URL) async throws -> CodexHelper {
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let helper = CodexHelper(try await launcher.launch(session: SessionID(UUID().uuidString.lowercased()), cwd: cwd))
        do { try await helper.rpc.initialize() } catch {
            await helper.stop()
            throw error
        }
        return helper
    }

    /// Starts one, asks and stops it.
    public static func ask(_ launcher: any CodexLaunching, _ method: String, _ params: [String: JSONValue] = [:], cwd: URL) async throws -> JSONValue {
        let helper = try await start(launcher, cwd: cwd)
        do {
            let answer = try await helper.request(method, params)
            await helper.stop()
            return answer
        } catch {
            await helper.stop()
            throw error
        }
    }

    public func request(_ method: String, _ params: [String: JSONValue] = [:], timeout: Duration = .seconds(30)) async throws -> JSONValue {
        try await rpc.request(method, params, timeout: timeout)
    }

    public func stop() async {
        await rpc.connection.closeInput()
        await rpc.connection.terminate()
        rpc.close()
    }
}
