import AppCore
import Layouts
import SwiftUI

/// The app shell: renders the active Layout file through the Component registry (layouts.md).
public struct AppRootView: View {
    @State private var model: AppModel?
    @State private var startupError: String?
    @State private var registry = DefaultComponents.makeRegistry()

    public init() {}

    public var body: some View {
        Group {
            if let model {
                LayoutView(node: model.layouts.layout.root, registry: registry)
                    .environment(model)
                    .environment(model.toggles)
                    .environment(model.motion)
            } else if let startupError {
                ContentUnavailableView("Can't open the index", systemImage: "exclamationmark.triangle",
                                       description: Text(startupError))
            } else {
                ProgressView()
            }
        }
        .frame(minWidth: 720, minHeight: 440)
        .task {
            guard model == nil else { return }
            do {
                let m = try AppModel()
                m.start()
                model = m
            } catch {
                startupError = String(describing: error)
            }
        }
    }
}

/// Registers the built-in components (layouts.md, "Component registry").
@MainActor
public enum DefaultComponents {
    public static func makeRegistry() -> ComponentRegistry {
        let r = ComponentRegistry()
        r.register(.sessionList, title: "Sessions") { _ in SessionListView() }
        r.register(.transcript, title: "Transcript") { _ in TranscriptPlaceholderView() }
        r.register(.terminal, title: "Terminal") { _ in
            ContentUnavailableView("No terminal", systemImage: "terminal",
                                   description: Text("Open the Session in the terminal to start one."))
        }
        r.register(.composer, title: "Composer") { _ in EmptyView() }
        r.register(.catchUpCard, title: "Catch-up card") { _ in EmptyView() }
        r.register(.debugPanel, title: "Debug") { _ in DebugPanelView() }
        return r
    }
}
