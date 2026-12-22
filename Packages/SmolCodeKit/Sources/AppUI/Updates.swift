import AppCore
import AppKit
import Sparkle
import SwiftUI

/// In-app updates through Sparkle 2 (ADR 0127). The feed is the latest GitHub release's `appcast.xml`
/// (`SUFeedURL` in Info.plist); each update is a zip whose EdDSA signature is checked against `SUPublicEDKey`.
/// Sparkle asks once, on the second launch, whether to check automatically: nothing is fetched before that yes,
/// and "Check for Updates…" always works. A check is one HTTPS request; no process runs until an update is
/// installed (Sparkle's installer, on quit or on "Install and Relaunch").
///
/// Off in Debug builds and in builds with another bundle ID (scratch and perf copies), so those never offer to
/// replace themselves with a release. `updatesInScratchBuild` turns it on in a scratch copy, for testing the
/// update path end to end.
@MainActor @Observable
public final class AppUpdater {
    public static let shared = AppUpdater()
    static let scratchOverrideKey = "updatesInScratchBuild"

    /// Whether "Check for Updates…" can run now (false while a check or an install is under way).
    private(set) var canCheck = false
    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observation: NSKeyValueObservation?

    var isAvailable: Bool { controller != nil }

    private init() {
        guard Self.isEnabled(bundle: .main, defaults: .standard) else { controller = nil; return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        // Sparkle changes the property on the main thread.
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let value = change.newValue ?? false
            MainActor.assumeIsolated { self?.canCheck = value }
        }
    }

    static func isEnabled(bundle: Bundle, defaults: UserDefaults) -> Bool {
        #if DEBUG
        return false
        #else
        guard bundle.object(forInfoDictionaryKey: "SUFeedURL") != nil,
              bundle.object(forInfoDictionaryKey: "SUPublicEDKey") != nil else { return false }
        return bundle.bundleIdentifier == AppIdentity.bundleIdentifier || defaults.bool(forKey: scratchOverrideKey)
        #endif
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    /// Checks once a day in the background. Sparkle stores it in the app's UserDefaults.
    var checksAutomatically: Bool {
        get { access(keyPath: \.checksAutomatically); return controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            withMutation(keyPath: \.checksAutomatically) { controller?.updater.automaticallyChecksForUpdates = newValue }
        }
    }

    /// Downloads a found update quietly and installs it when the app quits, instead of asking.
    var installsAutomatically: Bool {
        get {
            access(keyPath: \.installsAutomatically); return controller?.updater.automaticallyDownloadsUpdates ?? false
        }
        set {
            withMutation(keyPath: \.installsAutomatically) { controller?.updater.automaticallyDownloadsUpdates = newValue }
        }
    }
}

/// The app menu's "Check for Updates…" (after About).
struct CheckForUpdatesButton: View {
    @State private var updater = AppUpdater.shared

    var body: some View {
        if updater.isAvailable {
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheck)
        }
    }
}

/// Settings › Updates.
struct UpdatesSettingsSection: View {
    @State private var updater = AppUpdater.shared

    var body: some View {
        Section {
            if updater.isAvailable {
                Toggle("Check for updates automatically", isOn: $updater.checksAutomatically)
                Toggle("Download and install updates automatically", isOn: $updater.installsAutomatically)
                    .disabled(!updater.checksAutomatically)
            }
        } header: {
            Text("Updates")
        } footer: {
            Text(updater.isAvailable
                 ? "Once a day the app asks GitHub whether a newer release exists; nothing else is sent. A downloaded update installs when you quit. Check for Updates… is in the \(AppIdentity.name) menu."
                 : "Updates are off in this build (a development or test copy).")
                .font(.ui(.caption)).foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
