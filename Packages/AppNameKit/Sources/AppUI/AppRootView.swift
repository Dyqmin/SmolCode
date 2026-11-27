import AppCore
import SwiftUI

/// App shell placeholder. In Milestone 1 this renders the default Layout file via the Component registry
/// instead of a hard-coded hierarchy (docs/architecture/layouts.md).
public struct AppRootView: View {
    public init() {}

    public var body: some View {
        NavigationSplitView {
            List {
                Text("No sessions indexed yet")
                    .foregroundStyle(.secondary)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 260)
        } detail: {
            ContentUnavailableView(AppIdentity.name, systemImage: "text.bubble",
                                   description: Text("Scaffold only. Nothing runs yet."))
        }
    }
}
