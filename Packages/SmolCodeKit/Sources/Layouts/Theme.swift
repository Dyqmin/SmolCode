import AppCore
import AppKit
import CoreGraphics
import SwiftUI
import Synchronization

/// The one spring used for all motion, in physical terms. Derived into both SwiftUI and Core Animation
/// so AppKit and SwiftUI parts settle identically (docs/product/principles.md).
public struct SpringToken: Sendable, Codable, Equatable {
    public var mass: CGFloat
    public var stiffness: CGFloat
    public var damping: CGFloat

    public init(mass: CGFloat = 1, stiffness: CGFloat, damping: CGFloat) {
        self.mass = mass
        self.stiffness = stiffness
        self.damping = damping
    }

    /// Damping ratio ζ = c / (2√(km)). 1 is critically damped (no overshoot); the default 0.8 overshoots slightly.
    public var dampingRatio: CGFloat { damping / (2 * (stiffness * mass).squareRoot()) }
}

/// Spacing scale in points: the 4 pt grid, plus 2 pt for the tightest gaps (visual-design.md, "Spacing";
/// ADR 0075). Padding and stack spacing in AppUI use these, never raw numbers (a unit test checks it). A
/// tuned value off the scale is a sum of tokens (28 = `l + s`).
public struct Spacing: Sendable, Codable, Equatable {
    /// Icon to its badge, lines of a tight stack.
    public var xxs: CGFloat = 2
    /// Icon to label, rows of a compact list.
    public var xs: CGFloat = 4
    /// Between controls; a reply's rows.
    public var s: CGFloat = 8
    /// Inside cards and fields.
    public var m: CGFloat = 12
    /// Inside panels; between groups.
    public var ml: CGFloat = 16
    public var l: CGFloat = 20
    public var xl: CGFloat = 24
    public var xxl: CGFloat = 32
    public init() {}

    /// Between panels (sidebar, Session, Files, side chat): none, they meet at a hairline.
    public var panelGap: CGFloat { 0 }
    /// How wide the hairline between panels can be grabbed, into both panels.
    public var panelGrab: CGFloat { s }

    /// The token called `name` ("xs", "m"…, or `panelGap`), for Layout files; nil or an unknown name is 0.
    /// Padding from a token list, CSS order: one name for all edges; two: vertical, horizontal; three: top,
    /// horizontal, bottom; four: top, trailing, bottom, leading. `none` is 0 (ADR 0103).
    public func edges(_ spec: String?) -> EdgeInsets {
        let v = (spec ?? "").split(separator: " ").map { named(String($0)) }
        switch v.count {
        case 1: return EdgeInsets(top: v[0], leading: v[0], bottom: v[0], trailing: v[0])
        case 2: return EdgeInsets(top: v[0], leading: v[1], bottom: v[0], trailing: v[1])
        case 3: return EdgeInsets(top: v[0], leading: v[1], bottom: v[2], trailing: v[1])
        case 4: return EdgeInsets(top: v[0], leading: v[3], bottom: v[2], trailing: v[1])
        default: return EdgeInsets()
        }
    }

    public func named(_ name: String?) -> CGFloat {
        switch name {
        case "xxs": xxs
        case "xs": xs
        case "s": s
        case "m": m
        case "ml": ml
        case "l": l
        case "xl": xl
        case "xxl": xxl
        case "panelGap": panelGap
        default: 0
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Spacing()
        xxs = try c.decodeIfPresent(CGFloat.self, forKey: .xxs) ?? d.xxs
        xs = try c.decodeIfPresent(CGFloat.self, forKey: .xs) ?? d.xs
        s = try c.decodeIfPresent(CGFloat.self, forKey: .s) ?? d.s
        m = try c.decodeIfPresent(CGFloat.self, forKey: .m) ?? d.m
        ml = try c.decodeIfPresent(CGFloat.self, forKey: .ml) ?? d.ml
        l = try c.decodeIfPresent(CGFloat.self, forKey: .l) ?? d.l
        xl = try c.decodeIfPresent(CGFloat.self, forKey: .xl) ?? d.xl
        xxl = try c.decodeIfPresent(CGFloat.self, forKey: .xxl) ?? d.xxl
    }
}

/// Corner radii (always drawn continuous). Nested shapes are concentric: inner = outer − padding
/// (docs/product/visual-design.md).
public struct Radius: Sendable, Codable, Equatable {
    /// Inline code, tool rows, small buttons.
    public var small: CGFloat = 6
    /// Tabs, icon buttons' hover wash, comment cards.
    public var control: CGFloat = 8
    /// Code blocks, wash cards.
    public var medium: CGFloat = 10
    /// Prompt bubbles, message fields, sidebar rows, popover rows.
    public var bubble: CGFloat = 14
    /// Popovers, raised panels, the Picker (ADR 0089).
    public var large: CGFloat = 22
    /// The content panel and the composer: the largest, outermost shapes (ADR 0089).
    public var panel: CGFloat = 28
    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Radius()
        small = try c.decodeIfPresent(CGFloat.self, forKey: .small) ?? d.small
        control = try c.decodeIfPresent(CGFloat.self, forKey: .control) ?? d.control
        medium = try c.decodeIfPresent(CGFloat.self, forKey: .medium) ?? d.medium
        bubble = try c.decodeIfPresent(CGFloat.self, forKey: .bubble) ?? d.bubble
        large = try c.decodeIfPresent(CGFloat.self, forKey: .large) ?? d.large
        panel = try c.decodeIfPresent(CGFloat.self, forKey: .panel) ?? d.panel
    }
}

/// Sizes of the small controls (ADR 0075): icon buttons, the round send button, dismiss buttons.
public struct ControlMetrics: Sendable, Codable, Equatable {
    /// Icon buttons (action bars, panel headers) and the dismiss ×.
    public var icon: CGFloat = 22
    /// The round send / stop button of a message field.
    public var send: CGFloat = 26
    /// Round buttons in the header and the sidebar's header (ADR 0089).
    public var bar: CGFloat = 32
    /// The composer's round Send / Stop button (ADR 0100).
    public var composerSend: CGFloat = 38
    /// A prompt's image thumbnails, in the transcript and the composer (ADR 0170).
    public var imageThumbnail: CGFloat = 96
    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ControlMetrics()
        icon = try c.decodeIfPresent(CGFloat.self, forKey: .icon) ?? d.icon
        send = try c.decodeIfPresent(CGFloat.self, forKey: .send) ?? d.send
        bar = try c.decodeIfPresent(CGFloat.self, forKey: .bar) ?? d.bar
        composerSend = try c.decodeIfPresent(CGFloat.self, forKey: .composerSend) ?? d.composerSend
        imageThumbnail = try c.decodeIfPresent(CGFloat.self, forKey: .imageThumbnail) ?? d.imageThumbnail
    }
}

/// The app's own colors (visual-design.md, "Color"; ADRs 0089, 0097, 0098), as hex strings so a theme preset, a Layout or a
/// mod can override them. The accent is used in both surface styles; the shades and text levels in `ink` only.
public struct Palette: Sendable, Codable, Equatable {
    /// Warm near-white (ADR 0098, the stone palette): Send, the one primary action, focus, "on" chrome.
    public var accent = "#F3EFE8"
    /// The accent in light mode (system style): the warm near-black, so it stays visible on white.
    public var accentLight = "#1C1A17"
    /// Text and symbols drawn on an accent fill (Send's arrow, a prominent button's label), in ink.
    public var onAccent = "#1C1A17"
    /// Text on an accent fill in light mode.
    public var onAccentLight = "#FFFFFF"
    /// The selected sidebar row's fill (may carry alpha: "#RRGGBBAA").
    public var selection = "#F3EFE8"
    /// Text on the selected sidebar row.
    public var onSelection = "#1C1A17"
    /// Ink: the window behind everything; the sidebar sits directly on it.
    public var window = "#1C1A17"
    /// Ink: the sidebar. The same as the window: the content panel is what stands out.
    public var sidebar = "#1C1A17"
    /// Ink: the content panel (transcript, side chat).
    public var content = "#252320"
    /// Ink: filled tiles inside popovers (Session details).
    public var panel = "#33302C"
    /// Ink: raised panels over the content (popovers, alerts, the Picker, sheets).
    public var raised = "#2B2926"
    /// Ink: text fields you write in (the composer, the side chat's field; ADR 0100).
    public var field = "#2D2B27"
    /// Ink: a text field's 1 pt edge.
    public var fieldEdge = "#3A3733"
    /// Ink: body text in replies, a warm light gray.
    public var body = "#DCD6CC"
    /// Ink: chrome text, the first level (`.primary`: titles, Session names, menu rows; ADR 0099).
    public var text = "#F3EFE8"
    /// Ink: the second level (`.secondary`: metadata, details, hints in rows).
    public var textSecondary = "#A39C92"
    /// Ink: the third level (`.tertiary`: Section headers, captions, placeholders).
    public var textTertiary = "#9D978D"
    /// Ink: the faintest text (separators, disabled).
    public var textQuaternary = "#7D7973"
    /// Ink: headings and titles, brighter than body.
    public var heading = "#F8F5EF"
    /// Attention: working, a slow warm-gray pulse (ADR 0067).
    public var working = "#B1AA9F"
    /// Attention: needs you, a faster amber pulse.
    public var needsYou = "#FBBF24"
    /// Attention: done, not reviewed yet.
    public var done = "#4ADE80"
    /// Links in replies (ink): a calm blue, not the accent, like the desktop app.
    public var link = "#7AA8EE"
    /// The working dots of a running step (ADR 0105): Claude's coral, like the desktop app.
    public var activity = "#D97757"
    /// Lines added in a diff (counts and markers).
    public var added = "#4ADE80"
    /// Lines removed in a diff.
    public var removed = "#F87171"
    /// A merged pull request: a soft purple.
    public var merged = "#B794E6"
    /// Code colors by highlight role (`keyword`, `string`, `string.special`…; ADR 0123), ink only. A role missing
    /// here takes its parent's color (`string.special` → `string`), then the system color `SyntaxPalette` gives it.
    public var syntax: [String: String] = [:]

    public init() {}

    /// The light ink palette (ADR 0102): the stone shades turned over, paper-warm surfaces with warm near-black text.
    /// A preset's `lightPalette` overrides it token by token.
    public static let light: Palette = {
        var p = Palette()
        p.accent = "#1C1A17"; p.accentLight = "#1C1A17"; p.onAccent = "#FFFFFF"; p.onAccentLight = "#FFFFFF"
        p.selection = "#1C1A17"; p.onSelection = "#F8F5EF"
        p.window = "#EFEBE4"; p.sidebar = "#EFEBE4"; p.content = "#FAF8F4"; p.panel = "#E9E4DC"; p.raised = "#FFFFFF"
        p.field = "#FFFFFF"; p.fieldEdge = "#DDD7CD"
        p.body = "#3A3530"; p.heading = "#1C1A17"
        p.text = "#24211D"; p.textSecondary = "#645D54"; p.textTertiary = "#6C655D"; p.textQuaternary = "#878179"
        p.working = "#8A8378"; p.needsYou = "#CC7006"; p.done = "#159C47"; p.link = "#2F6BD8"
        p.added = "#12843C"; p.removed = "#DC2626"; p.merged = "#8250DF"; p.activity = "#C15F3C"
        return p
    }()

    /// Lenient: colors added later fall back to their defaults.
    public init(from decoder: any Decoder) throws {
        try self.init(from: decoder, defaults: Palette())
    }

    /// Lenient, with missing colors taken from `d` (the light palette falls back to `Palette.light`).
    public init(from decoder: any Decoder, defaults d: Palette) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ f: String) throws -> String { try c.decodeIfPresent(String.self, forKey: k) ?? f }
        accent = try v(.accent, d.accent); accentLight = try v(.accentLight, d.accentLight)
        onAccent = try v(.onAccent, d.onAccent); onAccentLight = try v(.onAccentLight, d.onAccentLight)
        selection = try v(.selection, d.selection); onSelection = try v(.onSelection, d.onSelection)
        window = try v(.window, d.window); sidebar = try v(.sidebar, d.sidebar); content = try v(.content, d.content)
        panel = try v(.panel, d.panel); raised = try v(.raised, d.raised)
        body = try v(.body, d.body); heading = try v(.heading, d.heading)
        field = try v(.field, d.field); fieldEdge = try v(.fieldEdge, d.fieldEdge)
        text = try v(.text, d.text); textSecondary = try v(.textSecondary, d.textSecondary)
        textTertiary = try v(.textTertiary, d.textTertiary); textQuaternary = try v(.textQuaternary, d.textQuaternary)
        working = try v(.working, d.working); needsYou = try v(.needsYou, d.needsYou)
        done = try v(.done, d.done); link = try v(.link, d.link)
        added = try v(.added, d.added); removed = try v(.removed, d.removed)
        merged = try v(.merged, d.merged)
        activity = try v(.activity, d.activity)
        syntax = try c.decodeIfPresent([String: String].self, forKey: .syntax) ?? d.syntax
    }

    /// The accent, in its light-appearance variant on light backgrounds.
    public var accentColor: Color { Self.adaptive(dark: accent, light: accentLight) }

    /// Text and symbols on an accent fill.
    public var onAccentColor: Color { Self.adaptive(dark: onAccent, light: onAccentLight) }

    public func color(_ hex: KeyPath<Palette, String>) -> Color { Color(nsColor: NSColor(hex: self[keyPath: hex])) }

    private static func adaptive(dark: String, light: String) -> Color {
        let d = NSColor(hex: dark), l = NSColor(hex: light)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? l : d })
    }

    /// The palette of the theme in use, for colors read outside a view's environment (Attention dots in AppKit
    /// rows). The app sets it whenever the theme changes.
    @MainActor public static var current = Theme.default.palette
}

/// Where code is drawn (ADR 0125): with the app's theme (replies, diffs) or the code theme (the Files panel and
/// Find in Files), which inherits the app's unless Settings › Code theme names another preset.
public enum SyntaxScope: Sendable {
    case app, code
}

/// The themes' code colors (`Palette.syntax`, ADR 0123), readable from any thread: code is highlighted off the main
/// actor and its colors are resolved when drawn, so a theme switch recolors code already laid out.
public enum SyntaxColors {
    private struct Tables {
        var app: [String: NSColor] = [:]
        /// nil while the code theme inherits the app's.
        var code: [String: NSColor]?
    }

    private static let tables = Mutex(Tables(app: Theme.default.palette.syntax.mapValues { NSColor(hex: $0) }))

    /// The app theme's colors; empty (system colors) on the system surface. Set with `Theme.current`.
    public static func set(_ hex: [String: String]) {
        tables.withLock { $0.app = hex.mapValues { NSColor(hex: $0) } }
    }

    /// The code theme's colors, or nil to inherit the app's. Set with `Theme.code`.
    public static func setCode(_ hex: [String: String]?) {
        tables.withLock { $0.code = hex?.mapValues { NSColor(hex: $0) } }
    }

    /// The color for `role` in `scope`, or for its nearest parent role (`string.special` → `string`); nil when the
    /// theme has none.
    public static func color(for role: String, scope: SyntaxScope = .app) -> NSColor? {
        tables.withLock { tables in
            let table = scope == .code ? tables.code ?? tables.app : tables.app
            var name = Substring(role)
            while true {
                if let c = table[String(name)] { return c }
                guard let dot = name.lastIndex(of: ".") else { return nil }
                name = name[..<dot]
            }
        }
    }
}

extension NSColor {
    /// "#RRGGBB" (or "#RRGGBBAA"); anything unreadable is magenta, so a typo in a Layout file shows.
    public convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else {
            self.init(srgbRed: 1, green: 0, blue: 1, alpha: 1); return
        }
        let rgba = s.count == 6 ? (v << 8) | 0xFF : v
        self.init(srgbRed: CGFloat((rgba >> 24) & 0xFF) / 255, green: CGFloat((rgba >> 16) & 0xFF) / 255,
                  blue: CGFloat((rgba >> 8) & 0xFF) / 255, alpha: CGFloat(rgba & 0xFF) / 255)
    }
}

/// Semantic colors: the app's palette for the accent and Attention, system colors for the rest.
public enum ThemeColor: String, Sendable, Codable, CaseIterable {
    case accent, primaryText, secondaryText, separator, error, success
    case needsYou, working, doneUnreviewed, idle
    /// A running step's working dots (ADR 0105).
    case activity

    @MainActor public var color: Color {
        let p = Palette.current
        switch self {
        case .accent: return p.accentColor
        case .primaryText: return .primary
        case .secondaryText: return .secondary
        case .separator: return Color(nsColor: .separatorColor)
        case .error: return Color(nsColor: .systemRed)
        case .success: return Color(nsColor: .systemGreen)
        case .needsYou: return p.color(\.needsYou)
        case .working: return p.color(\.working)
        case .doneUnreviewed: return p.color(\.done)
        case .idle: return Color(nsColor: .tertiaryLabelColor)
        case .activity: return p.color(\.activity)
        }
    }

    public static func attention(_ state: AttentionState) -> ThemeColor {
        switch state {
        case .needsYou: .needsYou
        case .working: .working
        case .doneUnreviewed: .doneUnreviewed
        case .idle: .idle
        }
    }
}

/// How the window and floating chrome are drawn (visual-design.md, "Surfaces"; ADR 0065), chosen by the theme
/// (ADR 0124).
public enum SurfaceStyle: String, Sendable, Codable, CaseIterable {
    /// System window backgrounds and clear Liquid Glass (the macOS preset), in the Appearance's tone.
    case system
    /// The window and sidebar are close opaque shades from `Palette`, cards are filled panels, floating chrome is
    /// ink glass with an edge (ADR 0065), dark or light by the Appearance (ADR 0102, 0124).
    case ink
}

/// The tone in use (ADR 0102, 0124): dark, or light with `Theme.lightPalette` on the ink surface.
public enum InkTone: String, Sendable, Codable, CaseIterable {
    case dark, light
}

/// Settings › Appearance (ADR 0124): dark, light, or the system's, for every theme. Which surface (the theme's own
/// colors or macOS's) is the theme's choice (`Theme.surface`; the macOS preset picks `system`).
public enum AppearanceMode: String, Sendable, Codable, CaseIterable {
    case dark, light, system

    /// The UserDefaults key.
    public static let key = "appearance"

    /// The tone to draw in, given the system's.
    public func tone(system: InkTone) -> InkTone {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: system
        }
    }

    /// Moves the settings from before ADR 0124 (`surfaceStyle` + `inkTone`) once: the System surface becomes the
    /// macOS preset with the system's appearance; ink keeps its preset and tone.
    public static func migrate(_ defaults: UserDefaults = .standard) {
        guard defaults.string(forKey: key) == nil,
              let surface = defaults.string(forKey: "surfaceStyle").flatMap(SurfaceStyle.init(rawValue:)) else { return }
        if surface == .system {
            defaults.set(ThemeStore.macOSPresetID, forKey: ThemeStore.selectionKey)
            defaults.set(AppearanceMode.system.rawValue, forKey: key)
        } else {
            defaults.set(defaults.string(forKey: "inkTone") == InkTone.light.rawValue ? "light" : "dark", forKey: key)
        }
        defaults.removeObject(forKey: "surfaceStyle")
        defaults.removeObject(forKey: "inkTone")
    }
}

/// Theme tokens shared by every Layout (and later, mods).
public struct Theme: Sendable, Codable, Equatable {
    public var spring: SpringToken
    public var spacing: Spacing
    public var radius: Radius
    /// The transcript's readable column: content is at most this wide, centered.
    public var readableWidth: CGFloat
    /// The preset's surface (ADR 0124): its own colors (`ink`, the default) or macOS's (`system`, the macOS preset).
    public var surface: SurfaceStyle
    public var type: Typography
    /// The colors in use. For light ink the app copies `lightPalette` here (`resolved(tone:)`).
    public var palette: Palette
    /// The preset's colors for light ink (ADR 0102); missing ones take `Palette.light`.
    public var lightPalette: Palette
    /// Dark or light: the resolved Appearance (ADR 0124). Picks the palette on the `ink` surface.
    public var inkTone: InkTone
    public var controls: ControlMetrics
    /// Font families for chrome and for replies (ADR 0089): switchable without touching a view.
    public var fonts: FontTokens

    public init(spring: SpringToken, spacing: Spacing = Spacing(), radius: Radius = Radius(), readableWidth: CGFloat = 728,
                surface: SurfaceStyle = .ink, type: Typography = Typography(), palette: Palette = Palette(),
                lightPalette: Palette = .light, inkTone: InkTone = .dark,
                controls: ControlMetrics = ControlMetrics(), fonts: FontTokens = FontTokens()) {
        self.spring = spring
        self.spacing = spacing
        self.radius = radius
        self.readableWidth = readableWidth
        self.surface = surface
        self.type = type
        self.palette = palette
        self.lightPalette = lightPalette
        self.inkTone = inkTone
        self.controls = controls
        self.fonts = fonts
    }

    /// Lenient: tokens a preset doesn't name, or added later, come from `base`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Theme.base
        spring = try c.decodeIfPresent(SpringToken.self, forKey: .spring) ?? d.spring
        spacing = try c.decodeIfPresent(Spacing.self, forKey: .spacing) ?? d.spacing
        radius = try c.decodeIfPresent(Radius.self, forKey: .radius) ?? d.radius
        readableWidth = try c.decodeIfPresent(CGFloat.self, forKey: .readableWidth) ?? d.readableWidth
        surface = try c.decodeIfPresent(SurfaceStyle.self, forKey: .surface) ?? d.surface
        type = try c.decodeIfPresent(Typography.self, forKey: .type) ?? d.type
        palette = try c.decodeIfPresent(Palette.self, forKey: .palette) ?? d.palette
        lightPalette = try c.decodeIfPresent(LightPalette.self, forKey: .lightPalette)?.palette ?? d.lightPalette
        inkTone = try c.decodeIfPresent(InkTone.self, forKey: .inkTone) ?? d.inkTone
        controls = try c.decodeIfPresent(ControlMetrics.self, forKey: .controls) ?? d.controls
        fonts = try c.decodeIfPresent(FontTokens.self, forKey: .fonts) ?? d.fonts
    }

    /// This theme in `tone`, on its own surface (ADR 0124); light ink takes the light palette.
    public func resolved(tone: InkTone) -> Theme {
        var t = self
        t.inkTone = tone
        if surface == .ink && tone == .light { t.palette = lightPalette }
        return t
    }

    /// The color scheme of this theme's tone, for a subtree drawn in another tone than the window (ADR 0126).
    public var colorScheme: ColorScheme { inkTone == .light ? .light : .dark }

    /// The AppKit appearance of this theme's tone, for AppKit views in such a subtree.
    @MainActor public var nsAppearance: NSAppearance? { NSAppearance(named: inkTone == .light ? .aqua : .darkAqua) }

    /// Ink in its dark tone: light text on dark shades (white edges, deep shadows, dark web content).
    public var isDarkInk: Bool { surface == .ink && inkTone == .dark }

    /// The theme in use, for code outside a view's environment (AppKit rows, `Font.ui`). The app sets it whenever
    /// the theme changes and rebuilds its views, so nothing keeps an old value.
    @MainActor public static var current = Theme.default {
        didSet {
            Palette.current = current.palette
            SyntaxColors.set(current.surface == .ink ? current.palette.syntax : [:])
        }
    }

    /// The code theme (ADR 0125) when Settings › Code theme names a preset; nil when it inherits `current`.
    @MainActor public static var code: Theme? {
        didSet { SyntaxColors.setCode(code.map { $0.surface == .ink ? $0.palette.syntax : [:] }) }
    }

    /// The theme a new install starts with, and every view and test without a chosen one: the default preset,
    /// JetBrains Islands (ADR 0186).
    public static let `default` = ThemePreset.bundled(ThemeStore.defaultPresetID)?.theme ?? base

    /// The tokens every preset builds on: a preset file names only what it changes. On its own it's the Stone preset.
    /// The spring is slightly underdamped (ζ = 0.8, ADR 0044): a small overshoot, settled in about 0.45 s.
    public static let base = Theme(spring: SpringToken(mass: 1, stiffness: 320, damping: 0.8 * 2 * 320.0.squareRoot()))
}

/// Decodes a preset's `lightPalette` leniently onto `Palette.light`, not the dark defaults.
private struct LightPalette: Decodable {
    var palette: Palette
    init(from decoder: any Decoder) throws { palette = try Palette(from: decoder, defaults: .light) }
}

/// Reading sizes for the transcript (visual-design.md, "Typography"; ADR 0040). Tuned against the desktop app:
/// prose a step above the macOS body size, with room between lines and blocks.
public struct Typography: Sendable, Codable, Equatable {
    /// Agent prose and prompts.
    public var prose: CGFloat = 15
    /// Extra space between wrapped lines of prose (≈1.5 line height at 15 pt).
    public var proseLineSpacing: CGFloat = 6
    /// Space between blocks of a reply (paragraphs, lists, code).
    public var blockSpacing: CGFloat = 14
    /// Step group lines and expanded steps: secondary, one step below prose.
    public var secondary: CGFloat = 14
    /// Code blocks, commands, paths.
    public var code: CGFloat = 13
    /// App chrome text: breadcrumbs, cards, list rows (the macOS body size).
    public var ui: CGFloat = 13
    /// Secondary chrome text: subtitles, details, monospaced file lists.
    public var uiSmall: CGFloat = 12
    /// Card labels, small badges and their glyphs.
    public var uiCaption: CGFloat = 11
    /// Disclosure chevrons beside a label.
    public var glyph: CGFloat = 9
    /// A title in chrome (the search preview).
    public var title: CGFloat = 17
    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Typography()
        prose = try c.decodeIfPresent(CGFloat.self, forKey: .prose) ?? d.prose
        proseLineSpacing = try c.decodeIfPresent(CGFloat.self, forKey: .proseLineSpacing) ?? d.proseLineSpacing
        blockSpacing = try c.decodeIfPresent(CGFloat.self, forKey: .blockSpacing) ?? d.blockSpacing
        secondary = try c.decodeIfPresent(CGFloat.self, forKey: .secondary) ?? d.secondary
        code = try c.decodeIfPresent(CGFloat.self, forKey: .code) ?? d.code
        ui = try c.decodeIfPresent(CGFloat.self, forKey: .ui) ?? d.ui
        uiSmall = try c.decodeIfPresent(CGFloat.self, forKey: .uiSmall) ?? d.uiSmall
        uiCaption = try c.decodeIfPresent(CGFloat.self, forKey: .uiCaption) ?? d.uiCaption
        glyph = try c.decodeIfPresent(CGFloat.self, forKey: .glyph) ?? d.glyph
        title = try c.decodeIfPresent(CGFloat.self, forKey: .title) ?? d.title
    }
}

/// How much of a component is covered by floating siblings of an `overlay` node, plus the window's own top
/// safe area (the toolbar). A scrolling component that runs under them insets its content by these.
public struct FloatingInsets: Sendable, Equatable {
    public var top: CGFloat = 0
    public var bottom: CGFloat = 0
    /// The toolbar's height above the component.
    public var safeTop: CGFloat = 0
    /// The overlay's width (the `trailing` child hides when it doesn't fit beside the readable column).
    public var width: CGFloat = 0
    /// Room an `aside` card takes at the trailing edge (ADR 0103), 0 while it doesn't show: a readable column moves left
    /// as far as it must to clear it (`AsideRoom.columnShift`, worked out at the column's width when it's laid out),
    /// while the scrolling view (and its scroller) still spans the full width.
    public var trailing: CGFloat = 0
    public init(top: CGFloat = 0, bottom: CGFloat = 0, safeTop: CGFloat = 0) {
        self.top = top
        self.bottom = bottom
        self.safeTop = safeTop
    }
}

extension EnvironmentValues {
    @Entry public var theme: Theme = .default
    /// The code theme (ADR 0125) for the Files panel and Find in Files; nil while it inherits `theme`.
    @Entry public var codeTheme: Theme? = nil
    @Entry public var floatingInsets = FloatingInsets()
    /// The room the `aside` card takes at the trailing edge while it shows, 0 otherwise (ADR 0103). Content centered in
    /// the readable column moves left by `AsideRoom.columnShift` of its own width: a width-dependent value published
    /// here instead changed the environment (and laid the window out twice) on every frame of a resize.
    @Entry public var asideReserve: CGFloat = 0
}

/// How a readable column clears the `aside` card (ADR 0103).
public enum AsideRoom {
    /// How far a readable column (`readableWidth` plus its `xl` margins) centered in `width` must move left to stay
    /// clear of a card taking `reserve` at the trailing edge: none while the centered column already clears it, at
    /// most `reserve` (the column then fills what's left). Given as trailing padding, which moves a centered column by
    /// half.
    public static func columnShift(width: CGFloat, reserve: CGFloat, theme: Theme) -> CGFloat {
        guard reserve > 0 else { return 0 }
        let column = theme.readableWidth + theme.spacing.xl * 2
        return min(reserve, max(0, column + 2 * reserve - width)).rounded()
    }

    /// Where the readable column goes in `width`: `readableWidth` at most, `xl` margins, clear of the card.
    public static func column(in width: CGFloat, reserve: CGFloat, theme: Theme) -> (x: CGFloat, width: CGFloat) {
        let margin = theme.spacing.xl
        let shift = columnShift(width: width, reserve: reserve, theme: theme)
        let column = max(0, min(theme.readableWidth, width - shift - 2 * margin))
        return ((width - column - 2 * margin - shift) / 2 + margin, column)
    }
}
