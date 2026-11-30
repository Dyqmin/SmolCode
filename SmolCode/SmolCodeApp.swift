import AppUI
import SwiftUI

/// App entry point. All code lives in Packages/SmolCodeKit; this target only hosts `AppUI`.
@main struct SmolCodeApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var lifecycle

    var body: some Scene {
        WindowGroup {
            AppRootView()
        }
        .defaultSize(width: 1180, height: 760)
        .windowStyle(.hiddenTitleBar)  // the app draws its own full-width top bar (ADR 0041)
        .commands { AppCommands() }
        Settings {
            AppSettingsView()
        }
    }
}
