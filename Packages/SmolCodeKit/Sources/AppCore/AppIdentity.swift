/// The single place that knows the app's name (ADR 0080). Renaming the app means changing this file, the
/// bundle ID and the package/folder names (see CLAUDE.md), and adding the old values to the `legacy…` lists.
public enum AppIdentity {
    public static let name = "SmolCode"

    /// The release build's bundle ID. Copies with another one (scratch, perf) don't offer updates (ADR 0127).
    public static let bundleIdentifier = "com.dominikdonoch.SmolCode"

    /// Marker env var set on every spawn (docs/architecture/process-lifecycle.md).
    public static let sessionMarkerEnvironmentKey = "SMOLCODE_SESSION"

    /// Folder name under ~/Library/Application Support for the index, Ledger, locks and Layouts.
    public static let supportFolderName = "SmolCode"

    // MARK: Earlier identities (the placeholder name `AppName`, ADR 0080)

    /// Markers of earlier builds. The audit still finds their processes, so a Session started by an older
    /// build is not missed after an update.
    public static let legacySessionMarkerEnvironmentKeys = ["APPNAME_SESSION"]

    /// Support folders of earlier builds, moved to `supportFolderName` once (`LegacyIdentityMigration`).
    public static let legacySupportFolderNames = ["AppName"]

    /// Bundle IDs of earlier builds, whose settings (UserDefaults) are copied over once.
    public static let legacyBundleIdentifiers = ["com.dominikdonochpersonalteam.AppName"]

    /// Every Marker key the audit looks for: the current one first.
    public static var allSessionMarkerEnvironmentKeys: [String] {
        [sessionMarkerEnvironmentKey] + legacySessionMarkerEnvironmentKeys
    }
}
