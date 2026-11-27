import AppUI
import SwiftUI

/// App entry point. All code lives in Packages/AppNameKit; this target only hosts `AppUI`.
@main struct AppNameApp: App {
    var body: some Scene {
        WindowGroup {
            AppRootView()
        }
        .commands { AppCommands() }
        Settings {
            AppSettingsView()
        }
    }
}
