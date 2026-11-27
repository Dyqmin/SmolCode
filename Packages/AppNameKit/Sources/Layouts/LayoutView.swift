import SwiftUI

/// Which child a `toggle` container shows, keyed by the toggle's `id`. Components flip it through the
/// environment (for example "Open in terminal"); the surface stays one view whose content changes.
@MainActor @Observable
public final class ToggleState {
    public var selection: [String: Int] = [:]
    public init() {}

    public func selected(_ id: String) -> Int { selection[id] ?? 0 }
    public func select(_ index: Int, in id: String) { selection[id] = index }
}

/// Renders a Layout tree through the Component registry.
public struct LayoutView: View {
    let node: LayoutNode
    let registry: ComponentRegistry
    @Environment(ToggleState.self) private var toggles
    @Environment(MotionSettings.self) private var motion
    @Environment(\.theme) private var theme

    public init(node: LayoutNode, registry: ComponentRegistry) {
        self.node = node
        self.registry = registry
    }

    public var body: some View {
        switch node {
        case .component(let id, let params):
            registry.view(for: id, params: params)
        case .split(let axis, let children):
            if axis == .horizontal {
                HSplitView { ForEach(children.indices, id: \.self) { child(children[$0]) } }
            } else {
                VSplitView { ForEach(children.indices, id: \.self) { child(children[$0]) } }
            }
        case .stack(let axis, let children):
            if axis == .horizontal {
                HStack(spacing: 0) { ForEach(children.indices, id: \.self) { child(children[$0]) } }
            } else {
                VStack(spacing: 0) { ForEach(children.indices, id: \.self) { child(children[$0]) } }
            }
        case .sidebar(let sidebar, let detail):
            NavigationSplitView {
                child(sidebar).navigationSplitViewColumnWidth(min: 220, ideal: 280)
            } detail: {
                child(detail)
            }
        case .toggle(let id, let children):
            let index = toggles.selected(id)
            ZStack {
                if children.indices.contains(index) {
                    child(children[index]).transition(.opacity)
                } else {
                    LayoutPlaceholder(message: "Toggle “\(id)” has no child \(index)")
                }
            }
            .animation(theme.spring.animation(reduceMotion: motion.reduceMotion), value: index)
        case .invalid(let reason):
            LayoutPlaceholder(message: reason)
        }
    }

    private func child(_ node: LayoutNode) -> LayoutView {
        LayoutView(node: node, registry: registry)
    }
}
