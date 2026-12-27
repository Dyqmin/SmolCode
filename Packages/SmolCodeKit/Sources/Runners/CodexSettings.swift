import AppCore
import Foundation

/// What a Codex turn runs with (ADR 0213, 0214). Sent with every turn; a running turn keeps what it started with.
public struct CodexTurnSettings: Sendable, Equatable {
    public var mode: CodexMode
    /// Nil: the thread's own, or Codex's default for a new one.
    public var model: String?
    public var effort: String?
    /// Plan mode: its instructions, and nothing is written unasked. Codex's own plan mode leaves the sandbox as it was (codex-facts).
    public var plans: Bool

    public init(mode: CodexMode = .manual, model: String? = nil, effort: String? = nil, plans: Bool = false) {
        self.plans = plans
        self.mode = mode
        self.model = model
        self.effort = effort
    }

    /// `turn/start`'s fields.
    var turnFields: [String: JSONValue] {
        var fields = plans ? mode.planPolicy : mode.turnPolicy
        if let model { fields["model"] = .string(model) }
        if let effort { fields["effort"] = .string(effort) }
        return fields
    }
}

/// Codex's three permission modes: who is asked, and the sandbox. The reviewer always goes along: without it Codex may
/// review approvals itself, and none would reach the user.
public enum CodexMode: Sendable, Equatable, CaseIterable {
    /// Asks the user before anything outside the folder or the network.
    case manual
    /// The same, but Codex's own reviewer answers.
    case auto
    /// Never asks, no sandbox.
    case bypass

    private var policy: [String: JSONValue] {
        ["approvalPolicy": self == .bypass ? "never" : "on-request", "approvalsReviewer": self == .auto ? "auto_review" : "user"]
    }

    /// For `thread/start` and `thread/resume`.
    var threadPolicy: [String: JSONValue] {
        policy.merging(["sandbox": self == .bypass ? "danger-full-access" : "workspace-write"]) { $1 }
    }

    var turnPolicy: [String: JSONValue] {
        let sandbox: JSONValue = self == .bypass ? ["type": "dangerFullAccess"]
            : ["type": "workspaceWrite", "writableRoots": .array([]), "networkAccess": false,
               "excludeTmpdirEnvVar": false, "excludeSlashTmp": false]
        return policy.merging(["sandboxPolicy": sandbox]) { $1 }
    }

    /// While it plans: read-only, so whatever would change something asks. Bypass too, as it says how the plan is carried out.
    var planPolicy: [String: JSONValue] {
        (self == .bypass ? CodexMode.manual : self).policy.merging(["sandboxPolicy": ["type": "readOnly", "networkAccess": false]]) { $1 }
    }
}

/// The models Codex offers, and what its config picks when nothing else does.
public struct CodexCatalog: Sendable, Equatable, Codable {
    public struct Model: Sendable, Equatable, Codable, Identifiable {
        public var id: String
        public var name: String
        public var summary: String
        public var isDefault: Bool
        public var efforts: [Effort]
        public var defaultEffort: String?

        public init(id: String, name: String, summary: String, isDefault: Bool = false, efforts: [Effort], defaultEffort: String?) {
            (self.id, self.name, self.summary) = (id, name, summary)
            (self.isDefault, self.efforts, self.defaultEffort) = (isDefault, efforts, defaultEffort)
        }
    }

    public struct Effort: Sendable, Equatable, Codable, Identifiable {
        public var id: String
        public var summary: String

        public init(id: String, summary: String) { (self.id, self.summary) = (id, summary) }
    }

    public var models: [Model]
    public var configModel: String?
    public var configEffort: String?

    public init(models: [Model], configModel: String? = nil, configEffort: String? = nil) {
        self.models = models
        self.configModel = configModel
        self.configEffort = configEffort
    }

    public func model(_ id: String?) -> Model? { models.first { $0.id == id } }

    /// `model/list`'s models.
    static func models(ofList list: JSONValue) -> [Model] {
        (list["data"]?.arrayValue ?? []).compactMap { m in
            guard let id = m["model"]?.stringValue, m["hidden"]?.boolValue != true else { return nil }
            return Model(id: id, name: m["displayName"]?.stringValue ?? id, summary: m["description"]?.stringValue ?? "",
                         isDefault: m["isDefault"]?.boolValue ?? false,
                         efforts: efforts(m["supportedReasoningEfforts"], id: "reasoningEffort"),
                         defaultEffort: m["defaultReasoningEffort"]?.stringValue)
        }
    }

    /// Codex's own copy of the list (`models_cache.json` in its folder), for before it has run here. Read only.
    public static func cached(in codexHome: URL) -> CodexCatalog? {
        guard let data = try? Data(contentsOf: codexHome.appending(path: "models_cache.json")),
              let root = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        let models = (root["models"]?.arrayValue ?? []).compactMap { m -> Model? in
            guard let id = m["slug"]?.stringValue, m["visibility"]?.stringValue == "list" else { return nil }
            return Model(id: id, name: m["display_name"]?.stringValue ?? id, summary: m["description"]?.stringValue ?? "",
                         isDefault: false, efforts: efforts(m["supported_reasoning_levels"], id: "effort"),
                         defaultEffort: m["default_reasoning_level"]?.stringValue)
        }
        return models.isEmpty ? nil : CodexCatalog(models: models)
    }

    private static func efforts(_ list: JSONValue?, id key: String) -> [Effort] {
        (list?.arrayValue ?? []).compactMap { e in
            e[key]?.stringValue.map { Effort(id: $0, summary: e["description"]?.stringValue ?? "") }
        }
    }
}

/// A skill as `skills/list` has it.
public struct CodexSkill: Sendable, Equatable {
    public enum Scope: String, Sendable { case user, repo, system, admin }
    public var name: String
    public var summary: String?
    public var scope: Scope?
    public var isPlugins: Bool
    public var file: URL

    /// Nil for one that's turned off.
    init?(_ json: JSONValue) {
        guard let name = json["name"]?.stringValue, let path = json["path"]?.stringValue, json["enabled"]?.boolValue != false else { return nil }
        self.name = name
        summary = [json["interface"]?["shortDescription"], json["shortDescription"], json["description"]].lazy.compactMap { $0?.stringValue }.first { !$0.isEmpty }
        scope = json["scope"]?.stringValue.flatMap(Scope.init)
        isPlugins = json["pluginId"]?.stringValue != nil
        file = URL(fileURLWithPath: path)
    }
}
