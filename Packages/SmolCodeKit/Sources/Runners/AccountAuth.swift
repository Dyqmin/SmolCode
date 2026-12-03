import AppCore
import Foundation
import Processes

/// An Account's login as the CLI reports it (`claude auth status --json`; cli-facts, "Config folders and
/// accounts"). The app never reads the Keychain (ADR 0109).
public struct AccountAuthStatus: Sendable, Equatable {
    public var loggedIn: Bool
    /// `none`, `claude.ai`, `api_key`, `oauth_token`, `third_party`.
    public var method: String
    /// `firstParty`, `bedrock`, `vertex`, …
    public var provider: String?
    public var email: String?
    public var organization: String?
    public var subscription: String?
    /// Set when an environment variable supplies the key (`ANTHROPIC_API_KEY`).
    public var apiKeySource: String?
    /// The folder the CLI actually used, for a sanity check against the Account's.
    public var configDirectory: String?

    public init(loggedIn: Bool, method: String, provider: String? = nil, email: String? = nil, organization: String? = nil,
                subscription: String? = nil, apiKeySource: String? = nil, configDirectory: String? = nil) {
        self.loggedIn = loggedIn
        self.method = method
        self.provider = provider
        self.email = email
        self.organization = organization
        self.subscription = subscription
        self.apiKeySource = apiKeySource
        self.configDirectory = configDirectory
    }

    /// The login comes from the environment, not from the Account's stored login: it applies to every Account.
    public var isFromEnvironment: Bool {
        apiKeySource != nil || method == "api_key" || method == "oauth_token" || method == "third_party"
    }

    public static func parse(_ data: Data) -> AccountAuthStatus? {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data), case .bool(let loggedIn)? = json["loggedIn"]
        else { return nil }
        return AccountAuthStatus(loggedIn: loggedIn, method: json["authMethod"]?.stringValue ?? "none",
                                 provider: json["apiProvider"]?.stringValue, email: json["email"]?.stringValue,
                                 organization: json["orgName"]?.stringValue, subscription: json["subscriptionType"]?.stringValue,
                                 apiKeySource: json["apiKeySource"]?.stringValue,
                                 configDirectory: json["configDirectory"]?.stringValue)
    }
}

public enum AccountAuth {
    public enum Failure: Error, Equatable { case noAnswer(stderr: String), timedOut }

    public static let statusArguments = ["auth", "status", "--json"]
    public static let loginArguments = ["auth", "login"]

    /// Runs `claude auth status --json` under the Account's folder. No model call. Spawned through the
    /// supervisor (Marker, Ledger); only on the user's request, never on viewing (principle 1).
    public static func status(supervisor: ProcessSupervisor, executable: URL, config: ClaudeConfigFolder, cwd: URL,
                              environment: [String: String] = ProcessInfo.processInfo.environment,
                              timeout: Duration = .seconds(15)) async throws -> AccountAuthStatus {
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let request = SpawnRequest(executable: executable, arguments: statusArguments, environment: environment,
                                   addedEnvironment: config.environment, workingDirectory: cwd,
                                   session: SessionID(UUID().uuidString.lowercased()), io: .pipes(stdin: .nullDevice))
        let process = try await supervisor.start(request)
        let connection = ProcessHeadlessConnection(process: process, supervisor: supervisor)
        let started = ContinuousClock.now
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            await connection.terminate()
        }
        defer { watchdog.cancel() }
        var output = ""
        for await line in connection.stdoutLines { output += line + "\n" }
        let exit = await connection.waitForExit()
        if let status = AccountAuthStatus.parse(Data(output.utf8)) { return status }
        if ContinuousClock.now - started >= timeout { throw Failure.timedOut }
        throw Failure.noAnswer(stderr: exit.stderr)
    }

    /// A shell script that runs `claude auth login` under the Account's folder, for Terminal to open: the CLI's
    /// own login flow, in front of the user. `CLAUDE_CONFIG_DIR` is unset for the Default Account.
    public static func loginScript(executable: URL, config: ClaudeConfigFolder) -> String {
        let folder = config.path.map { "export \(ClaudeConfigFolder.environmentKey)=\(shellQuoted($0))" }
            ?? "unset \(ClaudeConfigFolder.environmentKey)"
        return """
            #!/bin/zsh
            \(folder)
            \(shellQuoted(executable.path)) \(loginArguments.joined(separator: " "))
            echo
            echo "You can close this window."

            """
    }

    static func shellQuoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
