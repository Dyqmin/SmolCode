import Foundation

/// The Ledger as a JSON file (`ledger.json`) in a caller-provided directory; the app passes
/// `~/Library/Application Support/<AppIdentity.supportFolderName>/`. Every change rewrites the file
/// atomically. A missing or unreadable file reads as an empty Ledger (the audit still finds leaks by Marker).
public actor FileProcessLedger: ProcessLedger {
    public nonisolated let fileURL: URL
    private var cache: [LedgerEntry]?

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("ledger.json")
    }

    public func record(_ entry: LedgerEntry) async throws {
        var all = load().filter { !Self.sameRow($0, entry) }
        all.append(entry)
        try save(all)
    }

    public func remove(_ entry: LedgerEntry) async throws {
        let all = load()
        let kept = all.filter { !Self.sameRow($0, entry) }
        if kept.count != all.count { try save(kept) }
    }

    public func entries() async throws -> [LedgerEntry] { load() }

    private static func sameRow(_ a: LedgerEntry, _ b: LedgerEntry) -> Bool {
        a.session == b.session && a.pid == b.pid
    }

    private func load() -> [LedgerEntry] {
        if let cache { return cache }
        let loaded = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([LedgerEntry].self, from: $0) } ?? []
        cache = loaded
        return loaded
    }

    private func save(_ all: [LedgerEntry]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(all).write(to: fileURL, options: .atomic)
        cache = all
    }
}
