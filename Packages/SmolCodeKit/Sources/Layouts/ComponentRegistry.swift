import AppCore
import SwiftUI

/// What a component gets from its Layout node. Data (index, selected Session, Runners) comes from the shared
/// SwiftUI environment, never from the Layout file.
public struct ComponentContext: Sendable {
    public var id: ComponentID
    public var params: [String: JSONValue]

    public func string(_ key: String) -> String? { params[key]?.stringValue }
    public func bool(_ key: String) -> Bool? { params[key]?.boolValue }
    public func double(_ key: String) -> Double? { params[key]?.doubleValue }
}

/// One registered building block.
public struct ComponentDescriptor {
    public var id: ComponentID
    /// Human-readable name (debug view, placeholders, the generated schema's examples).
    public var title: String
    /// Parameter names this component reads. Unknown parameters are ignored, never an error.
    public var parameters: [String]
    /// Set for a panel beside the Session, which `PanelShell` places and slides.
    public var sidePanel: SidePanelSpec?
    public var make: @MainActor (ComponentContext) -> AnyView

    public init(id: ComponentID, title: String, parameters: [String] = [], sidePanel: SidePanelSpec? = nil,
                make: @escaping @MainActor (ComponentContext) -> AnyView) {
        self.id = id
        self.title = title
        self.parameters = parameters
        self.sidePanel = sidePanel
        self.make = make
    }
}

/// The Component registry: the only way a Layout reaches native views (ADR 0013).
@MainActor
public final class ComponentRegistry {
    public private(set) var descriptors: [ComponentID: ComponentDescriptor] = [:]

    public init() {}

    public var registered: Set<ComponentID> { Set(descriptors.keys) }

    public func register(_ descriptor: ComponentDescriptor) {
        descriptors[descriptor.id] = descriptor
    }

    public func register<V: View>(_ id: ComponentID, title: String, parameters: [String] = [],
                                  sidePanel: SidePanelSpec? = nil, @ViewBuilder make: @escaping @MainActor (ComponentContext) -> V) {
        register(ComponentDescriptor(id: id, title: title, parameters: parameters, sidePanel: sidePanel) { AnyView(make($0)) })
    }

    /// The view for a component, or a visible placeholder naming the missing component.
    public func view(for id: ComponentID, params: [String: JSONValue]) -> AnyView {
        guard let d = descriptors[id] else {
            return AnyView(LayoutPlaceholder(message: "Unknown component “\(id.rawValue)”"))
        }
        return d.make(ComponentContext(id: id, params: params))
    }

    public var jsonSchema: JSONValue {
        LayoutJSONSchema.make(componentIDs: descriptors.keys.sorted { $0.rawValue < $1.rawValue })
    }
}

/// Shown where a Layout names something that can't render. Visible, calm, never a crash or a blank window.
public struct LayoutPlaceholder: View {
    public var message: String
    public init(message: String) { self.message = message }

    public var body: some View {
        Label(message, systemImage: "square.dashed")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary, style: StrokeStyle(lineWidth: 1, dash: [4])))
            .accessibilityLabel(message)
    }
}
