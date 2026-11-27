/// Identifies a native building block a Layout can place (session list, transcript, terminal, …).
public struct ComponentID: Sendable, Hashable, Codable, RawRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// A Layout file is a tree of these nodes (docs/architecture/layouts.md). Unknown components
/// render as a visible placeholder, never a crash.
public indirect enum LayoutNode: Sendable, Codable, Equatable {
    case component(ComponentID)
    case split(axis: Axis, children: [LayoutNode])

    public enum Axis: String, Sendable, Codable { case horizontal, vertical }
}

/// The Component registry: the only way a Layout reaches native views.
public final class ComponentRegistry {
    public private(set) var registered: Set<ComponentID> = []

    public init() {}

    public func register(_ id: ComponentID) {
        registered.insert(id)
    }
}
