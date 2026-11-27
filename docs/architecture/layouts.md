# Layouts and theme

Module: `Layouts` (registry, decoding, theme), with rendering in `AppUI`. ADRs:
[0013](../decisions/0013-layouts-as-data-component-registry.md), [0018](../decisions/0018-one-spring-motion-token.md).

## Component registry

Native building blocks, each registered under a stable `ComponentID`:

| ComponentID | What |
|---|---|
| `sessionList` | The sidebar: Workspace › Section › Session |
| `transcript` | The grouped transcript (`NSTableView`) |
| `terminal` | The Runner-owned SwiftTerm view, or the "start terminal" placeholder |
| `composer` | The text field with Chip and Picker |
| `catchUpCard` | "Since you last looked" |
| `contextMeter` | Context-window usage (M2) |
| `diffView` | Changes made in the Session (M2) |
| `breadcrumb` | The jump bar (M2) |
| `debugPanel` | Diagnostics |

A component declares its ID, the parameters it accepts (decoded leniently) and its SwiftUI or AppKit view
factory. Components get their data from the shared environment (index, selected Session, Runners), never
from the Layout file.

## Layout files

- The **default UI is itself a Layout file**: `Layouts/Resources/default-layout.json`, bundled with the app.
- A user Layout in `~/Library/Application Support/AppName/Layouts/*.json` overrides it. FSEvents on that
  folder **hot-reloads** it.
- The format is a tree of nodes: containers (split, stack, sidebar, tabs/toggle) and component references
  with parameters. It carries a `schemaVersion`.
- **Unknown component IDs or a bad file never crash or blank the window.** An unknown node renders as a
  visible placeholder naming the missing component. An undecodable file falls back to the default Layout and
  shows the error in the debug view.
- The transcript ↔ terminal toggle is a container with one surface whose content switches, not two views
  swapping (morph, don't pop).

The node format in the scaffold (`LayoutNode`: `component`, `split`) is a placeholder. M1 defines the real
schema and generates a JSON Schema from it, so the later agent contract can reuse it.

## Theme tokens

`Theme` holds colors (semantic, falling back to system colors and the user's accent color), spacing, and the
**spring**.

### The spring

```swift
struct SpringToken { var mass, stiffness, damping: CGFloat }
spring.animation(reduceMotion:)            -> Animation?           // SwiftUI interpolatingSpring
spring.caAnimation(keyPath:reduceMotion:)  -> CASpringAnimation?   // AppKit / Core Animation
```

- One token for the whole app, in physical terms, derived into both SwiftUI and Core Animation, so mixed
  AppKit/SwiftUI surfaces settle together.
- Returns `nil` when Reduce Motion is on (`NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`, which
  is observed). Call sites treat `nil` as "apply the change instantly". It's one switch for the app.
- Morphs between SwiftUI surfaces (the Picker growing from the composer, typed `/rev` becoming a Chip) use
  Liquid Glass `glassEffectID` inside a `GlassEffectContainer` (macOS 26, ADR 0022), animated with the same
  token.
- Row height changes in the transcript run `noteHeightOfRows(withIndexesChanged:)` inside an
  `NSAnimationContext` driven by the same token.

## Future seams (build none of it now)

- **Mods:** JavaScriptCore behavior mods with a capability manifest (`network`, `exec`, `readFiles`), where
  only declared APIs are bridged. Seam: commands (`CommandSource.mod`) and components are registries, so mods
  register into them like built-ins.
- **Web panel:** one optional, shared, lazily created WKWebView panel. Seam: it would be a component ID.
- **Agent contract:** generated AGENTS.md, a JSON Schema for Layouts, a `.d.ts` for the mod API, a `check`
  command, and a control socket plus CLI. Seam: the Layout schema is generated from code, and intents are a
  closed enum (`AppIntent`) that a socket can carry later.
