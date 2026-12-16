import Foundation

/// A `UserDefaults` kept in memory and never written to disk, so one test's or one run's saved picks never leak
/// into another (`UserDefaults.standard` persists between `swift test` runs). Every typed getter and setter
/// (`string(forKey:)`, `set(_:forKey:)` with a `Bool`, …) goes through the three methods overridden here.
public final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    override public func object(forKey key: String) -> Any? {
        lock.withLock { values[key] }
    }

    override public func set(_ value: Any?, forKey key: String) {
        lock.withLock { values[key] = value }
    }

    override public func removeObject(forKey key: String) {
        lock.withLock { values[key] = nil }
    }
}
