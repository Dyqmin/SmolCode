/// The single place that knows the app's name. The app has no final name yet; `AppName` is a placeholder.
/// Renaming the app means changing this file, the bundle ID and the package/folder names (see CLAUDE.md).
public enum AppIdentity {
    public static let name = "AppName"

    /// Marker env var set on every spawn (docs/architecture/process-lifecycle.md).
    public static let sessionMarkerEnvironmentKey = "APPNAME_SESSION"

    /// Folder name under ~/Library/Application Support for the index, Ledger, locks and Layouts.
    public static let supportFolderName = "AppName"
}
