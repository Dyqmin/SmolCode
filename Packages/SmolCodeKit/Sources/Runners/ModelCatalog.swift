import AppCore
import Foundation

/// The models the CLI offers an Account, from the `initialize` control response's `models` (cli-facts, "Model
/// list"): each name `--model` takes (an alias, `default` or a full ID) with the model it runs as and the CLI's
/// own name for it ("Opus 5.5"). `default` resolves to the Account's default model, which follows the plan, so
/// the app keeps one list per Account (ADR 0175). With it, the settings' `model` (`get_settings`), which is what a
/// process started without `--model` runs. Undocumented payloads (ADR 0045); entries without a value or a name
/// are skipped, and a response without any gives nil.
public struct ModelCatalog: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        /// What `--model` and `set_model` take: `opus`, `default`, `claude-opus-4-8`, ….
        public var value: String
        /// The full model ID it runs as (`claude-opus-5-5`).
        public var resolvedModel: String?
        /// The CLI's name for it: "Opus 5.5"; "Default (recommended)" for `default`.
        public var displayName: String
        /// One line about it; for `default` it starts with the model ("Opus 5.5 · For complex work …").
        public var description: String?

        public init(value: String, resolvedModel: String?, displayName: String, description: String?) {
            self.value = value
            self.resolvedModel = resolvedModel
            self.displayName = displayName
            self.description = description
        }
    }

    public var entries: [Entry]
    /// The settings' `model` (`get_settings`' `effective.model`, which `--model` doesn't change; cli-facts "Model
    /// list"). Nil: none is set, so a process started without `--model` runs the plan's default.
    public var settingsModel: String?

    public init(entries: [Entry], settingsModel: String? = nil) {
        self.entries = entries
        self.settingsModel = settingsModel
    }

    public init?(initializeResponse json: JSONValue, settings: JSONValue? = nil) {
        let entries = (json["models"]?.arrayValue ?? []).compactMap { m -> Entry? in
            guard let value = m["value"]?.stringValue, let name = m["displayName"]?.stringValue else { return nil }
            return Entry(value: value, resolvedModel: m["resolvedModel"]?.stringValue, displayName: name,
                         description: m["description"]?.stringValue)
        }
        guard !entries.isEmpty else { return nil }
        self.entries = entries
        settingsModel = settings?["effective"]?["model"]?.stringValue
    }

    /// What a process started without `--model` runs: the settings' model, else `default`.
    public var modelWithoutChoice: String { settingsModel ?? "default" }

    public func entry(_ value: String) -> Entry? {
        entries.first { $0.value == value }
    }

    /// The model `name` runs as: `opus` → `claude-opus-5-5`, `default` → the Account's default. A full ID the list
    /// doesn't hold is itself. Nil for an alias the list doesn't hold (`best`, `opusplan`).
    public func resolvedModel(for name: String) -> String? {
        if let e = entry(name) { return e.resolvedModel ?? e.value }
        return name.hasPrefix("claude-") ? name : nil
    }

    /// The CLI's name for the model a full ID is: "Opus 5.5" for `claude-opus-5-5`. Never `default`'s
    /// "Default (recommended)". Nil when no entry runs as it.
    public func displayName(forModel id: String) -> String? {
        entries.first { $0.value != "default" && ($0.resolvedModel ?? $0.value) == id }?.displayName
    }
}
