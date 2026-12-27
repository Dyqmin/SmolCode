import Foundation
import Testing

/// Features own their state (ADR 0232): a store or a coordinator says what it needs, never the whole app, and `AppModel` gains no new part.
struct FeatureOwnershipTests {
    /// The files that extend `AppModel`. Only ever take from it: new state goes in a store, new work in its feature's own type.
    private static let extensions: Set = [
        "FileMentions.swift", "FindInFiles.swift", "FloatingComposer.swift", "HarnessEvent.swift", "HarnessRegistry.swift", "ModelMenu.swift",
        "PlanUsageCard.swift", "SessionControls.swift", "SessionFacts.swift", "TopBar.swift", "TranscriptFiles.swift",
    ]
    /// Owners by another name than `…Store` or `…Coordinator`.
    private static let otherOwners: Set = ["RuntimeBindings.swift", "SessionLifecycle.swift"]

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
        let files = try Self.files()
        let others = files.filter { Self.otherOwners.contains($0.lastPathComponent) }
        #expect(others.count == Self.otherOwners.count, "One was renamed or removed: change the list here.")
        let owners = files.filter { ["Store.swift", "Coordinator.swift"].contains(where: $0.lastPathComponent.hasSuffix) } + others
        #expect(owners.count > others.count)
        for file in owners {
            for (i, line) in try Self.code(file).enumerated() where line.contains("AppModel") {
                Issue.record("\(file.lastPathComponent):\(i + 1) reaches for the whole app: pass in what it needs.")
            }
        }
    }

    @Test func appModelGetsNoNewExtensions() throws {
        let found = try Self.files().filter { $0.lastPathComponent != "AppModel.swift" }
            .filter { try Self.code($0).contains { $0.contains("extension AppModel") } }.map(\.lastPathComponent)
        let new = Set(found).subtracting(Self.extensions).sorted(), gone = Self.extensions.subtracting(found).sorted()
        #expect(new.isEmpty, "Give the feature a type of its own.")
        #expect(gone.isEmpty, "These no longer extend it: take them off the list here.")
    }
}
