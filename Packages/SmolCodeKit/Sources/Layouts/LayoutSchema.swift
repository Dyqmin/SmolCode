import AppCore
import Foundation

/// Identifies a native building block a Layout can place (session list, transcript, terminal, …).
public struct ComponentID: Sendable, Hashable, Codable, RawRepresentable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    // The built-in components (layouts.md). The registry is open: anything can register more.
    public static let sessionList: ComponentID = "sessionList"
    /// The Session's bar (ADRs 0103, 0190): its title, the cache timer and Terminal.
    public static let topBar: ComponentID = "topBar"
    public static let sidebarBar: ComponentID = "sidebarBar"
    /// Where the Session runs (ADR 0103): environment, branch, changes. Floats in an `aside`.
    public static let environmentCard: ComponentID = "environmentCard"
    public static let transcript: ComponentID = "transcript"
    public static let terminal: ComponentID = "terminal"
    public static let composer: ComponentID = "composer"
    public static let contextMeter: ComponentID = "contextMeter"
    /// Retired (ADR 0145): the changes sheet. It draws nothing, so a Layout file that still names it shows no
    /// placeholder over the transcript.
    public static let diffView: ComponentID = "diffView"
    /// A proposed plan, with comments on selected text (ADR 0072).
    public static let planView: ComponentID = "planView"
    /// The pane beside the Session, with tabs (ADR 0194).
    public static let sidePane: ComponentID = "sidePane"
    /// The side pane's Side chat tab: forks to ask something on the side (ADR 0074). As a component it's retired
    /// and draws nothing.
    public static let sideChat: ComponentID = "sideChat"
    /// The side pane's Files tab: file tree and read-only code viewer (ADR 0112). As a component it's retired and
    /// draws nothing.
    public static let filesPanel: ComponentID = "filesPanel"
    /// The side pane's Changes tab: the Session's and git's changed files and their diffs (ADR 0196). Not a component.
    public static let changes: ComponentID = "changes"
    /// The side pane's Terminal tabs: plain shells in the Session's folder (ADR 0197). Not a component; `terminal` is the
    /// embedded terminal Strategy's.
    public static let shellTerminal: ComponentID = "shellTerminal"
    public static let debugPanel: ComponentID = "debugPanel"
    public static let sessionHeader: ComponentID = "sessionHeader"
}

public enum Axis: String, Sendable, Codable, CaseIterable { case horizontal, vertical }

/// One node of a Layout tree (schema version 1, docs/architecture/layouts.md).
///
/// JSON shapes:
/// - `{"component": "transcript", "params": {…}}`
/// - `{"kind": "split" | "stack", "axis": "horizontal" | "vertical", "children": [...]}`
/// - `{"kind": "sidebar", "sidebar": node, "detail": node}`
/// - `{"kind": "toggle", "id": "mainSurface", "children": [...]}`: one surface whose content switches.
/// - `{"kind": "overlay", "base": node, "top": node, "bottom": node}`: `top` and `bottom` (both optional)
///   float over `base`, which scrolls under them (the composer, the session header).
/// - `{"kind": "aside", "id": "environmentCard", "base": node, "aside": node}`: `aside` floats at the top-trailing
///   corner and `base` makes room for it while it fits (ADR 0103).
///
/// Decoding is lenient per node: an unknown `kind` or a malformed node becomes `.invalid`, which renders as
/// a visible placeholder. The rest of the tree still renders.
public indirect enum LayoutNode: Sendable, Equatable, Codable {
    case component(ComponentID, params: [String: JSONValue])
    case split(axis: Axis, children: [LayoutNode])
    /// `spacing` names a `Theme.spacing` token ("m", "ml"…); `padding` one to four, in CSS order ("none m m":
    /// top, sides, bottom); nil is none.
    case stack(axis: Axis, children: [LayoutNode], spacing: String? = nil, padding: String? = nil)
    /// `rail` (optional, ADR 0101) shows at the leading edge while the sidebar is hidden.
    case sidebar(sidebar: LayoutNode, detail: LayoutNode, rail: LayoutNode? = nil)
    case toggle(id: String, children: [LayoutNode])
    /// The content panel (ADR 0090): its child on a rounded surface a step above the window.
    case panel(child: LayoutNode)
    /// `trailing` floats at the top-trailing corner, beside the readable column (ADR 0057).
    case overlay(base: LayoutNode, top: LayoutNode?, bottom: LayoutNode?, trailing: LayoutNode? = nil)
    /// `aside` floats at the top-trailing corner; `base` is inset by its width while it shows and fits. Whether
    /// it shows lives in `ToggleState` under `id` (ADR 0103).
    case aside(id: String, base: LayoutNode, aside: LayoutNode)
    case invalid(reason: String)

    public static let kinds = ["split", "stack", "sidebar", "toggle", "overlay", "panel", "aside"]

    private enum Key: String, CodingKey { case component, params, kind, axis, children, sidebar, detail, id, base, top, bottom, trailing, child, spacing, padding, rail, aside }

    public init(from decoder: any Decoder) throws {
        guard let c = try? decoder.container(keyedBy: Key.self) else {
            self = .invalid(reason: "a node must be a JSON object")
            return
        }
        if let id = try? c.decode(String.self, forKey: .component) {
            self = .component(ComponentID(rawValue: id), params: (try? c.decode([String: JSONValue].self, forKey: .params)) ?? [:])
            return
        }
        let kind = (try? c.decode(String.self, forKey: .kind)) ?? "<missing>"
        let children = { (try? c.decode([LayoutNode].self, forKey: .children)) ?? [] }
        let axis = (try? c.decode(Axis.self, forKey: .axis)) ?? .vertical
        switch kind {
        case "split": self = .split(axis: axis, children: children())
        case "stack":
            self = .stack(axis: axis, children: children(), spacing: try? c.decode(String.self, forKey: .spacing),
                          padding: try? c.decode(String.self, forKey: .padding))
        case "panel":
            self = .panel(child: (try? c.decode(LayoutNode.self, forKey: .child)) ?? .invalid(reason: "child is missing"))
        case "sidebar":
            self = .sidebar(
                sidebar: (try? c.decode(LayoutNode.self, forKey: .sidebar)) ?? .invalid(reason: "sidebar is missing"),
                detail: (try? c.decode(LayoutNode.self, forKey: .detail)) ?? .invalid(reason: "detail is missing"),
                rail: try? c.decode(LayoutNode.self, forKey: .rail))
        case "toggle":
            self = .toggle(id: (try? c.decode(String.self, forKey: .id)) ?? "toggle", children: children())
        case "overlay":
            self = .overlay(base: (try? c.decode(LayoutNode.self, forKey: .base)) ?? .invalid(reason: "base is missing"),
                            top: try? c.decode(LayoutNode.self, forKey: .top),
                            bottom: try? c.decode(LayoutNode.self, forKey: .bottom),
                            trailing: try? c.decode(LayoutNode.self, forKey: .trailing))
        case "aside":
            self = .aside(id: (try? c.decode(String.self, forKey: .id)) ?? "aside",
                          base: (try? c.decode(LayoutNode.self, forKey: .base)) ?? .invalid(reason: "base is missing"),
                          aside: (try? c.decode(LayoutNode.self, forKey: .aside)) ?? .invalid(reason: "aside is missing"))
        default:
            self = .invalid(reason: "unknown node kind \"\(kind)\"")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .component(let id, let params):
            try c.encode(id, forKey: .component)
            if !params.isEmpty { try c.encode(params, forKey: .params) }
        case .split(let axis, let children):
            try c.encode("split", forKey: .kind); try c.encode(axis, forKey: .axis); try c.encode(children, forKey: .children)
        case .stack(let axis, let children, let spacing, let padding):
            try c.encode("stack", forKey: .kind); try c.encode(axis, forKey: .axis); try c.encode(children, forKey: .children)
            try c.encodeIfPresent(spacing, forKey: .spacing); try c.encodeIfPresent(padding, forKey: .padding)
        case .panel(let child):
            try c.encode("panel", forKey: .kind); try c.encode(child, forKey: .child)
        case .sidebar(let sidebar, let detail, let rail):
            try c.encode("sidebar", forKey: .kind); try c.encode(sidebar, forKey: .sidebar); try c.encode(detail, forKey: .detail)
            try c.encodeIfPresent(rail, forKey: .rail)
        case .toggle(let id, let children):
            try c.encode("toggle", forKey: .kind); try c.encode(id, forKey: .id); try c.encode(children, forKey: .children)
        case .overlay(let base, let top, let bottom, let trailing):
            try c.encode("overlay", forKey: .kind); try c.encode(base, forKey: .base)
            try c.encodeIfPresent(top, forKey: .top); try c.encodeIfPresent(bottom, forKey: .bottom)
            try c.encodeIfPresent(trailing, forKey: .trailing)
        case .aside(let id, let base, let aside):
            try c.encode("aside", forKey: .kind); try c.encode(id, forKey: .id)
            try c.encode(base, forKey: .base); try c.encode(aside, forKey: .aside)
        case .invalid(let reason):
            try c.encode("invalid", forKey: .kind); try c.encode(reason, forKey: .id)
        }
    }

    /// Every component ID referenced in the tree, in order.
    public var componentIDs: [ComponentID] {
        switch self {
        case .component(let id, _): [id]
        case .split(_, let children), .stack(_, let children, _, _), .toggle(_, let children): children.flatMap(\.componentIDs)
        case .panel(let child): child.componentIDs
        case .sidebar(let s, let d, let r): s.componentIDs + (r?.componentIDs ?? []) + d.componentIDs
        case .overlay(let base, let top, let bottom, let trailing):
            (top?.componentIDs ?? []) + base.componentIDs + (bottom?.componentIDs ?? []) + (trailing?.componentIDs ?? [])
        case .aside(_, let base, let aside): base.componentIDs + aside.componentIDs
        case .invalid: []
        }
    }
}

/// A Layout file: `{"schemaVersion": 1, "root": node}`.
public struct LayoutFile: Sendable, Equatable, Codable {
    public static let currentSchemaVersion = 1
    public var schemaVersion: Int
    public var root: LayoutNode

    public init(schemaVersion: Int = LayoutFile.currentSchemaVersion, root: LayoutNode) {
        self.schemaVersion = schemaVersion
        self.root = root
    }

    public enum LoadError: Error, Equatable, CustomStringConvertible {
        case unreadable(String)
        case undecodable(String)
        case unsupportedSchemaVersion(Int)

        public var description: String {
            switch self {
            case .unreadable(let s): "Can't read the Layout file: \(s)"
            case .undecodable(let s): "The Layout file isn't valid: \(s)"
            case .unsupportedSchemaVersion(let v): "Layout schemaVersion \(v) isn't supported (this app reads \(LayoutFile.currentSchemaVersion))"
            }
        }
    }

    public static func decode(_ data: Data) -> Result<LayoutFile, LoadError> {
        do {
            let file = try JSONDecoder().decode(LayoutFile.self, from: data)
            guard file.schemaVersion == currentSchemaVersion else { return .failure(.unsupportedSchemaVersion(file.schemaVersion)) }
            return .success(file)
        } catch {
            return .failure(.undecodable(String(describing: error)))
        }
    }

    /// The bundled default Layout. It ships with the app, so failing to decode it is a build defect.
    public static let bundledDefault: LayoutFile = {
        let url = Bundle.module.url(forResource: "default-layout", withExtension: "json")!
        switch decode(try! Data(contentsOf: url)) {
        case .success(let file): return file
        case .failure(let error): fatalError("bundled default-layout.json is invalid: \(error)")
        }
    }()
}

/// JSON Schema for Layout files, generated from the code above (the seam for the later agent contract).
public enum LayoutJSONSchema {
    public static func make(componentIDs: [ComponentID]) -> JSONValue {
        func s(_ v: String) -> JSONValue { .string(v) }
        let nodeRef: JSONValue = .object(["$ref": s("#/$defs/node")])
        let children: JSONValue = .object(["type": s("array"), "items": nodeRef])
        let axis: JSONValue = .object(["enum": .array(Axis.allCases.map { s($0.rawValue) })])
        func container(_ kind: String, _ props: [String: JSONValue], required: [String]) -> JSONValue {
            var p = props
            p["kind"] = .object(["const": s(kind)])
            return .object(["type": s("object"), "properties": .object(p),
                            "required": .array((["kind"] + required).map(s)), "additionalProperties": .bool(false)])
        }
        let component: JSONValue = .object([
            "type": s("object"),
            "properties": .object([
                "component": .object(["type": s("string"), "examples": .array(componentIDs.map { s($0.rawValue) })]),
                "params": .object(["type": s("object")]),
            ]),
            "required": .array([s("component")]), "additionalProperties": .bool(false),
        ])
        let node: JSONValue = .object(["oneOf": .array([
            component,
            container("split", ["axis": axis, "children": children], required: ["children"]),
            container("stack", ["axis": axis, "children": children, "spacing": .object(["type": s("string")]),
                                "padding": .object(["type": s("string")])], required: ["children"]),
            container("panel", ["child": nodeRef], required: ["child"]),
            container("sidebar", ["sidebar": nodeRef, "detail": nodeRef, "rail": nodeRef], required: ["sidebar", "detail"]),
            container("toggle", ["id": .object(["type": s("string")]), "children": children], required: ["id", "children"]),
            container("overlay", ["base": nodeRef, "top": nodeRef, "bottom": nodeRef, "trailing": nodeRef], required: ["base"]),
            container("aside", ["id": .object(["type": s("string")]), "base": nodeRef, "aside": nodeRef], required: ["base", "aside"]),
        ])])
        return .object([
            "$schema": s("https://json-schema.org/draft/2020-12/schema"),
            "title": s("Layout"),
            "type": s("object"),
            "properties": .object([
                "schemaVersion": .object(["const": .number(Double(LayoutFile.currentSchemaVersion))]),
                "root": nodeRef,
            ]),
            "required": .array([s("schemaVersion"), s("root")]),
            "$defs": .object(["node": node]),
        ])
    }
}
