import Foundation
import Testing

/// Features own their state (ADR 0232): a store or a coordinator says what it needs, never the whole app, and `AppModel` gains no new part.
struct FeatureOwnershipTests {
    /// Files that extend `AppModel`. Only ever lower it: new state goes in a store, new work in its feature's own type.
    private static let extensions = 28

    private static func code(_ file: URL) throws -> [String] {
        try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").map { $0.components(separatedBy: "//").first ?? "" }
    }

    private static func files() throws -> [URL] {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/AppUI").standardizedFileURL
        let files = try #require(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        try #require(files.count > 50)
        return files
    }

    @Test func storesAndCoordinatorsDontKnowTheApp() throws {
        let owners = try Self.files().filter { ["Store.swift", "Coordinator.swift"].contains(where: $0.lastPathComponent.hasSuffix) }
        #expect(!owners.isEmpty)
        for file in owners {
            for (i, line) in try Self.code(file).enumerated() where line.contains("AppModel") {
                Issue.record("\(file.lastPathComponent):\(i + 1) reaches for the whole app: pass in what it needs.")
            }
        }
    }

    @Test func appModelGetsNoNewExtensions() throws {
        let found = try Self.files().filter { $0.lastPathComponent != "AppModel.swift" }
            .filter { try Self.code($0).contains { $0.contains("extension AppModel") } }.map(\.lastPathComponent).sorted()
        #expect(found.count == Self.extensions, "More: give the feature a type of its own. Fewer: lower the number here. \(found)")
    }
}
