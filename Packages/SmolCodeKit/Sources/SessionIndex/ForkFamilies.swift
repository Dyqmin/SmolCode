import AppCore
import Foundation

/// A sidebar entry: a Session plus the forks shown under it (ADR 0039).
public struct SessionFamily: Sendable, Equatable, Identifiable {
    public var session: SessionSummary
    /// Forks of `session` in the same list, oldest first. Empty for most Sessions.
    public var forks: [SessionSummary]
    /// Nested Sessions it started (ADR 0205), and theirs with their forks, oldest first.
    public var children: [SessionSummary] = []
    /// Everything listed under it.
    public var members: [SessionSummary] { forks + children }
    public var id: String { session.id }
}

/// Groups a list of Sessions into fork families. Pure, so it's tested without a database.
///
/// Sessions sharing a `rootUuid` are one family: a fork starts with a copy of its parent's lines
/// (cli-facts, "Forks"). The family's oldest file (`bornAt`, then ID) is the original; it keeps its place in
/// `sessions` and every other member is listed under it, one level deep like the desktop app (a fork of a
/// fork goes under the original too). Members whose original isn't in this list stay on their own.
public enum ForkFamilies {
    /// `parents`: nested Session → the Session that started it. A child is listed under its parent's family when that
    /// is in the list too, one level deep; else it stays on its own.
    public static func group(_ sessions: [SessionSummary], parents: [String: String]) -> [SessionFamily] {
        var families = group(sessions)
        guard !parents.isEmpty else { return families }
        var homeOf: [String: String] = [:]  // member → its family's Session
        for f in families { for m in [f.session] + f.forks { homeOf[m.id] = f.id } }
        func home(_ id: String) -> String? {
            var at = id
            var seen: Set<String> = [id]
            while let parent = parents[at], let next = homeOf[parent] {
                guard seen.insert(next).inserted else { return nil }  // a loop: leave it alone
                at = next
            }
            return at == id ? nil : at
        }
        var children: [String: [SessionSummary]] = [:]
        families.removeAll { f in
            guard let top = home(f.id) else { return false }
            children[top, default: []] += [f.session] + f.forks
            return true
        }
        for i in families.indices {
            families[i].children = (children[families[i].id] ?? []).sorted { isOlder($0.bornAt, $0.id, than: $1.bornAt, $1.id) }
        }
        return families
    }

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
