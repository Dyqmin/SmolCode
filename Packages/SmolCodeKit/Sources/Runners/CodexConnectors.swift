import AppCore
import Foundation

// Codex's MCP servers (ADR 0229; codex-facts, "MCP servers"): what its config says, what the app switches off for a thread, and what a
// process says about them.

/// What `config/read` says about MCP servers in a folder. It holds secrets (`env`, headers): never kept, shown or logged. `servers` is
/// what may be shown.
struct CodexConnectorConfig {
    /// The servers a thread in the folder gets, plugins' aside: `config/read` doesn't list those.
    private(set) var effective: [String: JSONValue]
    /// What the config sets for plugins' servers, by plugin ID.
    private let plugins: JSONValue?
    /// The user's own file, the only one that can be written, and its version.
    let user: [String: JSONValue]
    let version: String?
    /// The repo's, from its `.codex/config.toml`: used, or not while the folder isn't trusted.
    private let project: [String: JSONValue]
    let untrusted: [String: JSONValue]

    init(_ answer: JSONValue) {
        func servers(_ config: JSONValue?) -> [String: JSONValue] { config?["mcp_servers"]?.objectValue ?? [:] }
        effective = servers(answer["config"])
        plugins = answer["config"]?["plugins"]
        let all = answer["layers"]?.arrayValue ?? []
        func layers(_ type: String) -> [JSONValue] { all.filter { $0["name"]?["type"]?.stringValue == type } }
        let own = layers("user").first { $0["name"]?["profile"]?.stringValue == nil } ?? layers("user").first
        (user, version) = (servers(own?["config"]), own?["version"]?.stringValue)
        // The nearest folder's comes first and wins.
        func projects(trusted: Bool) -> [String: JSONValue] {
            layers("project").filter { ($0["disabledReason"]?.stringValue == nil) == trusted }
                .reduce(into: [:]) { found, layer in found.merge(servers(layer["config"])) { nearer, _ in nearer } }
        }
        (project, untrusted) = (projects(trusted: true), projects(trusted: false))
    }

    /// It says how the server is reached; else it only changes one from another file.
    private static func defines(_ entry: JSONValue?) -> Bool { entry?["command"] != nil || entry?["url"] != nil }

    /// Defined by the repo, but not used until its folder is trusted.
    var waiting: [String: JSONValue] { untrusted.filter { effective[$0.key] == nil && Self.defines($0.value) } }

    func scope(of name: String) -> MCPServer.Scope {
        Self.defines(project[name]) || effective[name] == nil && untrusted[name] != nil ? .project : .user
    }

    /// The repo changes the server without defining it, so it can't be left without its definition: Codex refuses to start then.
    func onlyChangedByProject(_ name: String) -> Bool { [project[name], untrusted[name]].contains { $0 != nil && !Self.defines($0) } }

    /// The user's own list, which one from the app would replace.
    func disabledTools(of server: String, plugin: String? = nil) -> [JSONValue] {
        let entry = plugin.map { plugins?[$0]?["mcp_servers"]?[server] } ?? effective[server]
        return entry?["disabled_tools"]?.arrayValue ?? []
    }

    /// The servers for the UI: how each is reached, and only the names of its variables and headers.
    var servers: [MCPServer] {
        effective.merging(waiting) { $1 }.map { MCPServer(name: $0.key, scope: scope(of: $0.key), config: Self.shown($0.value)) }
            .sorted { ($0.scope == .project ? 0 : 1, $0.name) < ($1.scope == .project ? 0 : 1, $1.name) }
    }

    private static func shown(_ entry: JSONValue) -> JSONValue {
        func names(_ keys: [String]) -> JSONValue { .object(Dictionary(keys.map { ($0, "") }, uniquingKeysWith: { $1 })) }
        func keys(_ key: String) -> [String] { (entry[key]?.objectValue ?? [:]).keys.sorted() }
        if let url = entry["url"] {
            let token = entry["bearer_token_env_var"]?.stringValue == nil ? [] : ["Authorization"]
            return ["type": "http", "url": url, "headers": names(keys("http_headers") + keys("env_http_headers") + token)]
        }
        let passed = (entry["env_vars"]?.arrayValue ?? []).compactMap { $0.stringValue ?? $0["name"]?.stringValue }
        return ["type": "stdio", "command": entry["command"] ?? "", "args": entry["args"] ?? [], "env": names(keys("env") + passed)]
    }
}

/// What the app applies to a thread's MCP servers. Codex doesn't keep it with the thread, so it goes along with every start.
public struct CodexConnectorRules: Sendable, Equatable {
    public var selection: MCPSelection
    /// Tools allowed or blocked, by server.
    public var tools: [String: [String: MCPToolPolicy]]
    /// The plugin a server comes with, by the server's name.
    public var plugins: [String: String]

    public init(selection: MCPSelection = .all, tools: [String: [String: MCPToolPolicy]] = [:], plugins: [String: String] = [:]) {
        (self.selection, self.tools, self.plugins) = (selection, tools, plugins)
    }

    var isEmpty: Bool { selection == .all && tools.isEmpty }

    /// The thread's `config`; nil: nothing to change. Only for servers Codex knows: with another one it refuses to start.
    func overrides(for config: CodexConnectorConfig) -> JSONValue? {
        var servers: [String: JSONValue] = [:]
        for name in config.effective.keys {
            servers[name] = rule(for: name, own: config.disabledTools(of: name))
        }
        // The start itself may trust the folder and with it load the repo's servers. Whole, as Codex doesn't know them yet.
        for (name, entry) in config.waiting where !selection.includes(name) {
            servers[name] = .object((entry.objectValue ?? [:]).merging(["enabled": false]) { $1 })
        }
        var fromPlugins: [String: [String: JSONValue]] = [:]
        for (name, plugin) in plugins where config.effective[name] == nil {
            fromPlugins[plugin, default: [:]][name] = rule(for: name, own: config.disabledTools(of: name, plugin: plugin))
        }
        var out: [String: JSONValue] = [:]
        if !servers.isEmpty { out["mcp_servers"] = .object(servers) }
        let withRules = fromPlugins.filter { !$0.value.isEmpty }
        if !withRules.isEmpty { out["plugins"] = .object(withRules.mapValues { ["mcp_servers": .object($0)] }) }
        return out.isEmpty ? nil : .object(out)
    }

    private func rule(for server: String, own: [JSONValue]) -> JSONValue? {
        if !selection.includes(server) { return ["enabled": false] }
        guard let policies = tools[server] else { return nil }
        var out: [String: JSONValue] = [:]
        let blocked = policies.filter { $0.value == .block }.keys.sorted().map(JSONValue.string)
        if !blocked.isEmpty { out["disabled_tools"] = .array(own + blocked.filter { !own.contains($0) }) }
        let allowed = policies.filter { $0.value == .allow }.keys
        if !allowed.isEmpty { out["tools"] = .object(Dictionary(uniqueKeysWithValues: allowed.map { ($0, ["approval_mode": "approve"]) })) }
        return out.isEmpty ? nil : .object(out)
    }
}

/// What a process says about a folder's servers.
public struct CodexConnectorReport: Sendable, Equatable {
    /// From the config, without its secrets.
    public var servers: [MCPServer]
    public var status: [MCPServerStatus]
}

extension MCPServerStatus {
    /// A row of `mcpServerStatus/list`. Nil: ChatGPT's apps, which Codex serves as one server and aren't set up here.
    init?(codex row: JSONValue, scope: (String) -> MCPServer.Scope) {
        guard let name = row["name"]?.stringValue, name != "codex_apps" else { return nil }
        let plugin = row["pluginId"]?.stringValue, problem = row["toolsError"]?.stringValue, auth = row["authStatus"]?.stringValue
        let state: State = switch row["runtimeStatus"]?.stringValue {
        case "disabled": .disabled
        case "starting": .pending
        case "authenticationRequired": .needsAuth
        // Not started: Codex knows its tools from before and starts it with the first call.
        case _ where problem == nil: .connected
        default: auth == "notLoggedIn" ? .needsAuth : .failed
        }
        let tools = (row["tools"]?.objectValue ?? [:]).map { name, tool in
            MCPTool(name: name, description: tool["description"]?.stringValue, readOnly: tool["annotations"]?["readOnlyHint"]?.boolValue ?? false)
        }
        self.init(name: name, state: state, origin: plugin == nil ? .config : .plugin, scope: plugin == nil ? scope(name).rawValue : nil,
                  error: state == .failed ? problem.map(Self.short) : nil, tools: tools.sorted { $0.name < $1.name },
                  address: Self.address(row["httpUrl"]?.stringValue), signedIn: auth == "oAuth", pluginID: plugin)
    }

    /// Codex's errors name its own types and repeat themselves, and may have the whole address: only what went wrong is left.
    static func short(_ error: String) -> String {
        var text = error
        if let type = text.range(of: ">] error: ", options: .backwards) { text = String(text[type.upperBound...]) }
        for lead in ["MCP startup failed: ", "handshaking with MCP server failed: ", "Client error: ", "HTTP request failed: ", "http/request failed: "]
        where text.hasPrefix(lead) { text.removeFirst(lead.count) }
        text = text.replacing(#/ for url \([^)]*\)/#, with: "").replacing(#/, when send initialize request.*/#, with: "")
        // "connection closed: initialize response: connection closed: initialize response"
        let half = (text.count - 2) / 2
        if half > 0, text.prefix(half) == text.suffix(half), text.dropFirst(half).hasPrefix(": ") { text = String(text.prefix(half)) }
        return text.count > 200 ? text.prefix(200) + "…" : text
    }
}

/// A Codex process that answers requests: a Session's, or a helper.
@MainActor
protocol CodexAnswering: AnyObject {
    func request(_ method: String, _ params: [String: JSONValue], timeout: Duration) async throws -> JSONValue
}
extension CodexHelper: CodexAnswering {}
extension CodexRunner: CodexAnswering {}

extension CodexAnswering {
    func connectorConfig(in folder: URL) async throws -> CodexConnectorConfig {
        CodexConnectorConfig(try await request("config/read", ["cwd": .string(folder.path), "includeLayers": true], timeout: .seconds(30)))
    }

    /// The servers as the thread has them. Tries the failed ones again. Never `detail: "full"`: that starts a second copy of each.
    func connectorReport(thread: String, in folder: URL) async throws -> CodexConnectorReport {
        let config = try await connectorConfig(in: folder)
        var status: [MCPServerStatus] = [], cursor: String?
        repeat {
            var fields: [String: JSONValue] = ["threadId": .string(thread), "detail": "toolsAndAuthOnly"]
            fields["cursor"] = cursor.map(JSONValue.string)
            // As long as the slowest server that doesn't answer.
            let page = try await request("mcpServerStatus/list", fields, timeout: .seconds(120))
            status += (page["data"]?.arrayValue ?? []).compactMap { MCPServerStatus(codex: $0, scope: config.scope) }
            cursor = page["nextCursor"]?.stringValue
        } while cursor != nil
        return CodexConnectorReport(servers: config.servers, status: status)
    }
}

/// The servers that are starting, by thread, from `mcpServer/startupStatus/updated`. Asked for before they're up, a status starts each a
/// second time.
struct CodexConnectorStartup {
    private var starting: [String: Set<String>] = [:]
    /// Of one thread: another one that was given up isn't followed to its end.
    func isOver(in thread: String?) -> Bool { thread.flatMap { starting[$0] }?.isEmpty ?? true }

    mutating func note(_ params: JSONValue) {
        guard let thread = params["threadId"]?.stringValue, let name = params["name"]?.stringValue else { return }
        if params["status"]?.stringValue == "starting" { starting[thread, default: []].insert(name) } else { starting[thread]?.remove(name) }
    }

    /// Waits until `isOver` holds for a moment, as the first ones are told just after the thread's start. At most `limit`.
    @MainActor static func settle(limit: Duration = .seconds(60), _ isOver: () -> Bool) async throws {
        let start = ContinuousClock.now
        var quiet = 0
        while quiet < 2, ContinuousClock.now - start < limit {
            try await Task.sleep(for: .milliseconds(250))
            quiet = isOver() ? quiet + 1 : 0
        }
    }
}

extension CodexRunner {
    /// Starts, resumes or forks the thread with the Connectors' rules, read against the config as it is now.
    func openThread(_ method: String, _ fields: [String: JSONValue], in folder: URL) async throws -> JSONValue {
        let rules = connectorRules()
        guard !rules.isEmpty else { return try await request(method, fields) }
        let before = try await connectorConfig(in: folder)
        var fields = fields
        fields["config"] = rules.overrides(for: before)
        let answer = try await request(method, fields)
        // A new thread trusts its folder, and the repo's servers came without their tools' rules. Nothing was said in it yet: another
        // one takes its place, before the first prompt. (A resume or a fork doesn't trust.)
        guard method == "thread/start", before.waiting.keys.contains(where: { rules.selection.includes($0) && rules.tools[$0] != nil }),
              let first = answer["thread"]?["id"] else { return answer }
        let now = try await connectorConfig(in: folder)
        guard now.waiting.count < before.waiting.count else { return answer }
        _ = try await request("thread/unsubscribe", ["threadId": first])
        fields["config"] = rules.overrides(for: now)
        return try await request(method, fields)
    }

    /// The servers of the running thread, once they have started. Nil: there's none.
    public func connectorReport(in folder: URL) async throws -> CodexConnectorReport? {
        try await CodexConnectorStartup.settle { connectorStartup.isOver(in: threadID) }
        guard let threadID else { return nil }
        return try await connectorReport(thread: threadID, in: folder)
    }

    /// Takes a changed config or sign-in into the running thread, from its next model call. Throws when it can't, as when a server the
    /// thread has a rule for is gone; the thread then goes on as it was.
    public func reloadConnectors() async throws { _ = try await request("config/mcpServer/reload", [:]) }
}

/// A Codex process that's asked about a folder's servers without a Session (ADR 0229). Started only by a click.
@MainActor
public final class CodexConnectorHelper {
    private let helper: CodexHelper
    private let folder: URL
    private var startup = CodexConnectorStartup()
    private var thread: Task<String, any Error>?
    /// How sign-ins ended, by their ID: nil: it worked.
    private var ended: [String: String?] = [:]
    private var logins: [String: String] = [:]
    private var isOver = false

    private init(_ helper: CodexHelper, _ folder: URL) {
        (self.helper, self.folder) = (helper, folder)
        Task { [weak self, notes = helper.notifications] in
            for await (method, params) in notes { self?.note(method, params) }
            self?.isOver = true
        }
    }

    public static func start(_ launcher: any CodexLaunching, in folder: URL) async throws -> CodexConnectorHelper {
        guard FileManager.default.fileExists(atPath: folder.path) else {
            throw CodexError(method: "cwd", message: "the folder \(folder.path) is gone")
        }
        return CodexConnectorHelper(try await CodexHelper.start(launcher, cwd: folder), folder)
    }

    private func note(_ method: String, _ params: JSONValue) {
        switch method {
        case "mcpServer/startupStatus/updated": startup.note(params)
        case "mcpServer/oauthLogin/completed":
            guard let id = params["loginId"]?.stringValue else { return }
            ended[id] = .some(params["success"]?.boolValue == true ? nil : params["error"]?.stringValue.map(MCPServerStatus.short) ?? "the sign-in failed")
        default: break
        }
    }

    /// A repo's servers are only known to a thread. This one isn't saved, and with a read-only sandbox it doesn't make Codex trust the folder.
    private func threadID() async throws -> String {
        if let thread { return try await thread.value }
        let starting = Task { [helper, folder] in
            let answer = try await helper.request("thread/start", ["cwd": .string(folder.path), "ephemeral": true, "sandbox": "read-only", "approvalPolicy": "never"])
            guard let id = answer["thread"]?["id"]?.stringValue else { throw CodexError(method: "thread/start", message: "no thread ID") }
            return id
        }
        thread = starting
        do { return try await starting.value } catch {
            thread = nil
            throw error
        }
    }

    public func report() async throws -> CodexConnectorReport {
        let thread = try await threadID()
        try await CodexConnectorStartup.settle { startup.isOver(in: thread) || isOver }
        return try await helper.connectorReport(thread: thread, in: folder)
    }

    /// Codex takes the browser's callback itself, for five minutes, so the helper has to stay until `signInEnd` has an answer.
    public func signIn(_ server: String) async throws -> MCPAuthStart {
        let answer = try await helper.request("mcpServer/oauth/login", ["name": .string(server), "threadId": .string(try await threadID()), "timeoutSecs": 300])
        guard let url = answer["authorizationUrl"]?.stringValue.flatMap(URL.init), let id = answer["loginId"]?.stringValue else {
            throw CodexError(method: "mcpServer/oauth/login", message: "no sign-in page in the answer")
        }
        logins[server] = id
        return MCPAuthStart(url: url, callbackExpected: true)
    }

    public enum SignInEnd: Equatable, Sendable { case signedIn, failed(String) }

    /// Nil: it still waits for the browser.
    public func signInEnd(_ server: String) -> SignInEnd? {
        if let id = logins[server], let end = ended[id] { return end.map(SignInEnd.failed) ?? .signedIn }
        return isOver ? .failed("Codex exited") : nil
    }

    public func reload() async throws { _ = try await helper.request("config/mcpServer/reload") }

    public func stop() async { await helper.stop() }
}

extension SupervisedCodexLauncher {
    /// `codex mcp logout`: the app server has no request for it.
    public func signOut(of server: String, in folder: URL) async throws {
        let said = try await MCPConfigCommand.run(["mcp", "logout", "--", server], supervisor: supervisor, executable: executable, cwd: folder,
                                                  environment: environment, addedEnvironment: home.map { ["CODEX_HOME": $0.path] } ?? [:])
        // It succeeds when there was nothing to remove, too.
        if said.hasPrefix("No ") { throw MCPConfigCommand.Failure(message: said) }
    }
}
