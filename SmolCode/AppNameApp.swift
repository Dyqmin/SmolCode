import AppUI
import SwiftUI

/// App entry point. All code lives in Packages/AppNameKit; this target only hosts `AppUI`.
@main struct AppNameApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var lifecycle

    var body: some Scene {
        WindowGroup {
            AppRootView()
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands { AppCommands() }
        Settings {
            AppSettingsView()
        }
    }
}
