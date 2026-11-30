import AppCore
import Foundation
import Testing
@testable import AppUI

@Suite struct LegacyIdentityMigrationTests {
    let base = FileManager.default.temporaryDirectory.appending(path: "legacy-\(UUID().uuidString)")
    var fm: FileManager { .default }

    @Test func movesTheLegacySupportFolderWithItsContents() throws {
        let old = base.appending(path: AppIdentity.legacySupportFolderNames[0])
        try fm.createDirectory(at: old.appending(path: "Layouts"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: old.appending(path: "Layouts/layout.json"))
        defer { try? fm.removeItem(at: base) }

        #expect(LegacyIdentityMigration.moveSupportFolder(in: base) == old)
        let current = base.appending(path: AppIdentity.supportFolderName)
        #expect(fm.fileExists(atPath: current.appending(path: "Layouts/layout.json").path))
        #expect(!fm.fileExists(atPath: old.path))
    }

    @Test func leavesAnExistingCurrentFolderAlone() throws {
        let old = base.appending(path: AppIdentity.legacySupportFolderNames[0])
        let current = base.appending(path: AppIdentity.supportFolderName)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try fm.createDirectory(at: current, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        #expect(LegacyIdentityMigration.moveSupportFolder(in: base) == nil)
        #expect(fm.fileExists(atPath: old.path))
    }

    @Test func copiesLegacySettingsOnceWithoutOverwriting() throws {
        let suite = "legacy-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("ink", forKey: "kept")
        var legacy: [String: Any] = ["surface": "system", "kept": "system"]

        LegacyIdentityMigration.copySettings(into: defaults) { _ in legacy }
        #expect(defaults.string(forKey: "surface") == "system")
        #expect(defaults.string(forKey: "kept") == "ink")

        legacy["late"] = true
        LegacyIdentityMigration.copySettings(into: defaults) { _ in legacy }
        #expect(defaults.object(forKey: "late") == nil)
    }
}
