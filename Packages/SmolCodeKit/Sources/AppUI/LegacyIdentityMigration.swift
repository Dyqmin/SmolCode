import AppCore
import Foundation

/// Carries data from an earlier identity over to the current one, once, at launch (ADR 0080). Never
/// touches anything under `~/.claude`.
public enum LegacyIdentityMigration {
    static let doneKey = "migratedFromLegacyIdentity"

    /// Moves the first legacy support folder that exists to the current one, if the current one doesn't
    /// exist yet. Returns the folder it moved, if any.
    @discardableResult
    public static func moveSupportFolder(in applicationSupport: URL,
                                         fileManager: FileManager = .default) -> URL? {
        let current = applicationSupport.appending(path: AppIdentity.supportFolderName)
        guard !fileManager.fileExists(atPath: current.path) else { return nil }
        for name in AppIdentity.legacySupportFolderNames {
            let old = applicationSupport.appending(path: name)
            guard fileManager.fileExists(atPath: old.path) else { continue }
            do {
                try fileManager.moveItem(at: old, to: current)
                return old
            } catch {
                return nil
            }
        }
        return nil
    }

    /// Copies settings from the first legacy bundle ID that has any into `defaults`, unless that was
    /// already done. Keys already set in `defaults` win.
    public static func copySettings(into defaults: UserDefaults,
                                    from legacyDomain: (String) -> [String: Any]?) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }
        for id in AppIdentity.legacyBundleIdentifiers {
            guard let old = legacyDomain(id), !old.isEmpty else { continue }
            for (key, value) in old where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
            return
        }
    }

    /// Both steps against the real locations. Call before anything reads settings or the support folder.
    public static func runAtLaunch() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        moveSupportFolder(in: support)
        copySettings(into: .standard) { UserDefaults.standard.persistentDomain(forName: $0) }
    }
}
