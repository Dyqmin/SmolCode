import AppCore
import Foundation

/// How Codex is logged in, and logging in (ADR 0228; codex-facts, "Accounts"). Codex keeps the login in its own folder; the app never
/// reads it.
enum CodexLogin {
    /// Works without the network. The email and the plan need it, so they may be missing.
    @MainActor
    static func status(_ request: (String, [String: JSONValue]) async throws -> JSONValue) async throws -> AccountAuthStatus {
        let auth = try await request("getAuthStatus", ["includeToken": false, "refreshToken": false])
        guard let method = auth["authMethod"]?.stringValue else {
            // A model provider of the user's own may need no login.
            return AccountAuthStatus(loggedIn: auth["requiresOpenaiAuth"]?.boolValue == false, method: "none")
        }
        guard method == "chatgpt" else { return AccountAuthStatus(loggedIn: true, method: method) }
        let account = (try? await request("account/read", [:]))?["account"]
        return AccountAuthStatus(loggedIn: true, method: method, email: account?["email"]?.stringValue,
                                 organization: account?["workspaceName"]?.stringValue, subscription: account?["planType"]?.stringValue)
    }

    /// `codexErrorInfo` of a turn's error.
    static func isRefused(_ info: JSONValue) -> Bool {
        if info.stringValue == "unauthorized" { return true }
        guard case .object(let kinds) = info else { return false }
        return kinds.values.contains { $0["httpStatusCode"]?.doubleValue == 401 }
    }
}

extension AccountAuthStatus {
    /// Paid by use, so there are no plan limits to show.
    public var isAPIKey: Bool { loggedIn && method == "apikey" }
}

extension CodexHelper {
    /// A login in the browser, as Codex has begun it.
    public struct Login {
        public var page: URL
        /// Nil: it worked; else why it didn't. The process has to run until then.
        public var ended: @MainActor () async -> String?
        public var cancel: @MainActor () async -> Void
    }

    public func loginStatus() async throws -> AccountAuthStatus { try await CodexLogin.status { try await self.request($0, $1) } }

    /// Changes nothing until the user finishes it on the page.
    public func logIn() async throws -> Login {
        let answer = try await request("account/login/start", ["type": "chatgpt"])
        guard let id = answer["loginId"]?.stringValue, let page = answer["authUrl"]?.stringValue.flatMap(URL.init(string:)), page.scheme == "https" else {
            throw CodexError(method: "account/login/start", message: "no login page")
        }
        return Login(page: page, ended: { [notifications] in
            for await note in notifications where note.method == "account/login/completed" && note.params["loginId"]?.stringValue == id {
                return note.params["success"]?.boolValue == true ? nil : note.params["error"]?.stringValue ?? "Codex didn't say why"
            }
            return "Codex stopped"
        }, cancel: { _ = try? await self.request("account/login/cancel", ["loginId": .string(id)]) })
    }
}
