import AppCore
import Foundation

/// A sidebar entry: a Session plus the forks shown under it (ADR 0039).
public struct SessionFamily: Sendable, Equatable, Identifiable {
    public var session: SessionSummary
    /// Forks of `session` in the same list, oldest first. Empty for most Sessions.
    public var forks: [SessionSummary]
    public var id: String { session.id }
}

/// Groups a list of Sessions into fork families. Pure, so it's tested without a database.
///
/// Sessions sharing a `rootUuid` are one family: a fork starts with a copy of its parent's lines
/// (cli-facts, "Forks"). The family's oldest file (`bornAt`, then ID) is the original; it keeps its place in
/// `sessions` and every other member is listed under it, one level deep like the desktop app (a fork of a
/// fork goes under the original too). Members whose original isn't in this list stay on their own.
public enum ForkFamilies {
    public static func group(_ sessions: [SessionSummary]) -> [SessionFamily] {
        var members: [String: [SessionSummary]] = [:]
        for s in sessions { if let root = s.rootUuid { members[root, default: []].append(s) } }
        func older(_ a: SessionSummary, _ b: SessionSummary) -> Bool { isOlder(a.bornAt, a.id, than: b.bornAt, b.id) }
        var originalOf: [String: String] = [:]  // rootUuid → original's id
        for (root, family) in members where family.count > 1 {
            originalOf[root] = family.min(by: older)!.id
        }
        return sessions.compactMap { s in
            guard let root = s.rootUuid, let original = originalOf[root] else { return SessionFamily(session: s, forks: []) }
            guard s.id == original else { return nil }  // listed under the original
            let forks = members[root]!.filter { $0.id != original }.sorted(by: older)
            return SessionFamily(session: s, forks: forks)
        }
    }

    /// The family order: born first (a file without a birth time last), then by ID.
    public static func isOlder(_ born: Date?, _ id: String, than otherBorn: Date?, _ otherID: String) -> Bool {
        switch (born, otherBorn) {
        case let (x?, y?) where x != y: x < y
        case (_?, nil): true
        case (nil, _?): false
        default: id < otherID
        }
    }
}

/// Where a fork came from (ADR 0176): the Session it was copied from, and the prompts its family had before it. The
/// fork's own conversation starts after the last of them.
public struct ForkOrigin: Sendable, Equatable {
    public var parent: SessionID
    /// Uuids of the prompts of every older member of the family.
    public var copiedPrompts: Set<String>

    public init(parent: SessionID, copiedPrompts: Set<String>) {
        self.parent = parent
        self.copiedPrompts = copiedPrompts
    }
}
