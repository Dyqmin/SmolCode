import Foundation

/// How full a Session's context is: the tokens the last main-thread API call sent (input + cache read +
/// cache write), or what the transcript says fills it (`ContextFill`), against the model's context window. Built from the JSONL alone; no process (principle 1).
public struct ContextUsage: Sendable, Equatable {
    public var tokens: Int
    public var window: Int
    /// True when the window came from the built-in table's fallback, not from the model id or a stream result.
    public var windowIsAssumed: Bool
    /// Token counts at which the conversation was compacted, oldest first.
    public var compactions: [Int]

    public init(tokens: Int, window: Int, windowIsAssumed: Bool = false, compactions: [Int] = []) {
        self.tokens = tokens
        self.window = window
        self.windowIsAssumed = windowIsAssumed
        self.compactions = compactions
    }

    public var fraction: Double { window > 0 ? min(Double(tokens) / Double(window), 1) : 0 }

    /// Tokens in context for one API call.
    public static func tokens(of usage: Usage) -> Int {
        usage.inputTokens + usage.cacheReadInputTokens + usage.cacheCreationInputTokens
    }
}

/// The tokens in context and the window they have to fit, as the transcript itself records them.
public struct ContextFill: Sendable, Equatable {
    public var tokens: Int
    public var window: Int
}

/// Context window per model. The JSONL doesn't record it (cli-facts, "Usage, cache and context"): a model id
/// with a `[1m]` suffix says 1M; otherwise a window learned from a headless `result` event wins; then the
/// windows observed for known models; otherwise the fallback, marked as assumed. A context already larger
/// than the window found proves a bigger one: 1M, marked as assumed.
public enum ContextWindows {
    public static let fallback = 200_000
    public static let oneMillion = 1_000_000
    /// Observed (cli-facts): haiku-5-5 in a stream result, opus-5-5 in the desktop app's context panel.
    static let known = ["claude-opus-5-5": oneMillion, "claude-haiku-5-5": oneMillion]

    public static func window(for model: String?, learned: [String: Int], tokens: Int = 0) -> (window: Int, assumed: Bool) {
        let found = lookup(model, learned: learned)
        return tokens > found.window ? (max(oneMillion, tokens), true) : found
    }

    private static func lookup(_ model: String?, learned: [String: Int]) -> (window: Int, assumed: Bool) {
        guard let model, !model.isEmpty else { return (fallback, true) }
        if model.lowercased().contains("[1m]") { return (oneMillion, false) }
        if let w = learned[model] ?? learned[base(model)] { return (w, false) }
        if let w = known[base(model)] { return (w, false) }
        return (fallback, true)
    }

    /// The model id without a bracketed suffix (`claude-x[1m]` → `claude-x`).
    static func base(_ model: String) -> String {
        model.split(separator: "[").first.map(String.init) ?? model
    }
}
