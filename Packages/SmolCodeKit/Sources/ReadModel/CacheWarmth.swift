import Foundation

/// The Cache ring's estimate: how much of the prompt cache's TTL is left since the last API response
/// (a read or a write refreshes it), and how much of the last call was served from cache. An estimate:
/// the server can evict earlier, which the JSONL never shows (glossary, "Cache ring").
public struct CacheWarmth: Sendable, Equatable {
    public var ttl: CacheTTL
    public var lastResponse: Date
    /// cache read / (input + cache read + cache write) of the last call; nil without usage.
    public var hitRatio: Double?

    public init(ttl: CacheTTL, lastResponse: Date, hitRatio: Double? = nil) {
        self.ttl = ttl
        self.lastResponse = lastResponse
        self.hitRatio = hitRatio
    }

    public static let steps = 12

    public var ttlSeconds: TimeInterval { ttl == .oneHour ? 3600 : 300 }

    /// Fraction of the TTL left, rounded down to one of `steps` steps: the ring changes in small jumps,
    /// never as a smooth drain (principles.md). 0 means cold.
    public func remaining(at now: Date) -> Double {
        let left = 1 - now.timeIntervalSince(lastResponse) / ttlSeconds
        guard left > 0 else { return 0 }
        return (min(left, 1) * Double(Self.steps)).rounded(.up) / Double(Self.steps)
    }

    public func isWarm(at now: Date) -> Bool { remaining(at: now) > 0 }

    public static func hitRatio(_ u: Usage) -> Double? {
        let total = ContextUsage.tokens(of: u)
        return total > 0 ? Double(u.cacheReadInputTokens) / Double(total) : nil
    }

    /// From the index's columns. Without a recorded TTL the CLI's default (5 minutes) is assumed.
    public static func from(ttl: String?, lastResponse: Date?, usage: Usage?) -> CacheWarmth? {
        from(ttl: ttl, lastResponse: lastResponse, hitRatio: usage.flatMap(hitRatio))
    }

    public static func from(ttl: String?, lastResponse: Date?, hitRatio: Double?) -> CacheWarmth? {
        guard let lastResponse else { return nil }
        return CacheWarmth(ttl: ttl.flatMap(CacheTTL.init(rawValue:)) ?? .fiveMinutes, lastResponse: lastResponse, hitRatio: hitRatio)
    }
}
