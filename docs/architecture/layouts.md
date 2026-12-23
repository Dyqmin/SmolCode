# Layouts and theme

Module: `Layouts` (registry, decoding, theme), with rendering in `AppUI`. ADRs:
[0013](../decisions/0013-layouts-as-data-component-registry.md), [0044](../decisions/0044-spring-slight-overshoot.md).

## Component registry

Native building blocks, each registered under a stable `ComponentID`:

| ComponentID | What |
|---|---|
| `sessionList` | The sidebar: Workspace › Section › Session |
| `sidebarBar` | The sidebar's bar (ADR 0190): room for the traffic lights and the window's controls (Show Sidebar, New Session, Find Session) |
| `topBar` | The Session's bar (ADRs 0103, 0190): "folder / title", the prompt cache timer (opens Usage), the environment card's button (ADR 0199), Terminal; the sidebar bar's controls too while its panel is at the window's edge |
| `environmentCard` | Where the Session runs (ADR 0103): environment, branch, Changes, Connectors. Placed in an `aside`; off until the Session bar's button or ⌘I shows it. Draws nothing for a new Session, whose screen (in `transcript`) has the card in its center (ADR 0199) |
| `transcript` | The grouped transcript (`NSTableView`) |
| `terminal` | The Runner-owned SwiftTerm view, or the "start terminal" placeholder |
| `composer` | The text field with Chip and Picker |
| `contextMeter` | Context-window usage (M2) |
| `diffView` | Retired (ADR 0145): the changes sheet; draws nothing, so an older Layout file naming it shows no placeholder |
| `planView` | A proposed plan, with comments on selected text and the plan decisions (ADR 0072) |
| `sidePane` | The side pane beside the Session's panel, with a tab each for Files (ADRs 0112, 0145) and the side chat (ADR 0074); no width while closed (ADR 0194) |
| `filesPanel`, `sideChat` | Retired as components (ADR 0194): they name the side pane's tabs, and draw nothing in a Layout |
| `debugPanel` | The Debug panel (⌥⌘I): diagnostics, beside the Session's panel; no width while closed (ADR 0193) |
| `sessionHeader` | Sets the window title; floats banners (left-behind Sessions, launch problems) over the transcript |

A component declares its ID, the parameters it accepts (decoded leniently) and its SwiftUI or AppKit view
factory. Components get their data from the shared environment (index, selected Session, Runners), never
from the Layout file.

## Layout files

- The **default UI is itself a Layout file**: `Layouts/Resources/default-layout.json`, bundled with the app.
- A user Layout in `~/Library/Application Support/SmolCode/Layouts/*.json` overrides it. FSEvents on that
  folder **hot-reloads** it.
- The format is a tree of nodes: containers (split, stack, sidebar, tabs/toggle) and component references
  with parameters. It carries a `schemaVersion`.
- **Unknown component IDs or a bad file never crash or blank the window.** An unknown node renders as a
  visible placeholder naming the missing component. An undecodable file falls back to the default Layout and
  shows the error in the debug view.
- The transcript ↔ terminal toggle is a container with one surface whose content switches, not two views
  swapping (morph, don't pop).

### Schema version 1

```jsonc
{"schemaVersion": 1, "root": <node>}
// node:
{"component": "transcript", "params": {…}}                       // a registered component
{"kind": "split" | "stack", "axis": "horizontal" | "vertical", "children": [<node>…]}
{"kind": "sidebar", "sidebar": <node>, "detail": <node>, "rail": <node>}  // SidebarContainer (ADR 0192); rail shows while the sidebar is hidden (ADR 0101)
{"kind": "toggle", "id": "mainSurface", "children": [<node>…]}   // one surface, content switches
{"kind": "overlay", "base": <node>, "top": <node>, "bottom": <node>, "trailing": <node>}  // float over base
{"kind": "panel", "child": <node>}                               // a square content panel (ADRs 0090, 0190)
{"kind": "aside", "id": "environmentCard", "base": <node>, "aside": <node>}  // a card at the top-trailing corner; base makes room (ADR 0103)
// "stack" also takes optional "spacing" (a Theme.spacing token: "m", "ml"…) and "padding": one to four tokens
// in CSS order ("none m m" = top none, sides m, bottom m; ADR 0103)
```

- Code: `LayoutFile`, `LayoutNode` (Layouts). Decoding is lenient **per node**: an unknown `kind` or a
  malformed node becomes `.invalid(reason:)` and renders as a placeholder; the rest of the tree renders.
  A wrong `schemaVersion` or invalid JSON falls back to the bundled default, with the error in the debug view.
- `LayoutJSONSchema.make(componentIDs:)` generates the JSON Schema from code (the agent-contract seam).
- The user file is `<Application Support>/SmolCode/Layouts/layout.json`. `LayoutStore` watches the folder
  with FSEvents and reloads on any change.
- Which child a `toggle` shows lives in `ToggleState`, keyed by the toggle `id`; components flip it
  (for example "Open in terminal").
- `overlay` ([ADR 0033](../decisions/0033-visual-design-language.md)): `top` and `bottom` are optional and
  size to their content; `base` fills the space and runs under them. The base reads how much is covered
  from the `floatingInsets` environment value (plus any top safe area as `safeTop`, 0 under the header)
  and insets its scrolling content by it; the transcript does, so it scrolls under the header's banners and the
  composer. Added to schema v1 without a version bump: older files still decode, and an older app shows an
  unknown `overlay` as a placeholder. `trailing` floats at the top-trailing corner without
  insetting the base and reads the overlay's width from `floatingInsets.width` (the default Layout leaves it empty since
  the changes sheet went, ADR 0145; without a `trailing` child the width stays 0, so a resize doesn't change the base's
  environment on every frame). The default Layout is `sidebar(stack(vertical: [sidebarBar, sessionList]), stack(horizontal:
  [panel(stack(vertical: [topBar, overlay(base: aside(environmentCard, base: overlay(top: [sessionHeader], base:
  toggle[transcript, terminal, planView], bottom: composer), aside: environmentCard))])), sidePane, debugPanel]))`
  (ADRs 0090, 0103, 0112, 0122, 0145, 0190, 0194). The panels meet with no gap (`spacing.panelGap` is 0; it stays a name a
  Layout file may use). A panel beside the Session draws a hairline at its leading edge and resizes from it with
  `panelResizeEdge`: a `spacing.panelGrab`-wide (8 pt) handle centered on the hairline.
- A horizontal `stack` is laid out by `PanelRow` (ADR 0112), not an `HStack`: every child gets its minimum width,
  then children with a bounded maximum (panels beside the Session: the side pane, Debug) get the extra up to it
  (first what makes each usable, the trailing one first, then an even share; ADR 0193), then
  unbounded ones (the Session's `panel`, which keeps at least `ContentPanelMetrics.minWidth`, 360 pt) the rest; a
  child that draws nothing gets no gap. The row never overflows the window. Each panel gives its width range as a
  layout value (`panelWidth`: the Session's `panel` 360…∞, side panels and the sidebar 0…their width), so the row
  doesn't measure it at no width and at unlimited width: those measurements laid the panels' whole content out at
  sizes they never take, kept by SwiftUI (~5 MB with the Session's and the Files panel), and ran again on every
  layout pass. A child without one is measured. The row takes the height it's given and measures heights only when
  there's none. `onGeometryChange` hides a layout value from the row: `panelWidth` goes after it. The `rail` slot of `sidebar` (ADR 0101) still decodes; the default
  Layout no longer uses it, since the bars hold the traffic lights.
- `aside` (ADR 0103): the `aside` child floats at the top-trailing corner, `spacing.m` in; while it shows (not in
  `ToggleState.asidesHidden`) and the base keeps at least 560 pt beside it, a readable column stays centered in the
  whole base and moves left only as far as it must to clear the card (the card's room is its width plus
  `2 × spacing.m`, plus the scroller's width when scroll bars always show). That room is the
  `asideReserve` environment value (0 while the card doesn't show), which an `overlay` passes on as
  `floatingInsets.trailing`; each readable column works out its own shift from its own width
  (`AsideRoom.columnShift`, as trailing padding) when it's laid out: `readableColumn` in a `Layout`, the transcript
  in its scroll view's `tile()` as a trailing content inset, with its scroller put back at the edge, so the column
  slides live during a resize like any other width change. Nothing published changes while a window resizes, except
  when the card hides or shows (ADR 0159): the shift as state changed the environment, and laid the window out twice,
  on every frame. Scroll views keep their full width. Without that room the card fades out. A child
  that draws nothing takes no room. A card the user hid takes no room: its component reads
  `ToggleState.asideVisible` and draws nothing. `AppModel` starts with the environment card hidden (ADR 0199).
- Each panel's own bar (`PanelBar`, ADR 0190) is the hidden title bar's strip, so the `sidebar` container's columns
  run to the window's top edge (they ignore the top safe area). What sits under a bar must not ignore it again: the
  transcript would run up under the bar.
- The window's controls (`WindowControls`) are one set drawn above the Layout by `AppRootView`; the bar at the window's
  leading edge only keeps their room. As a set per bar, toggling swapped the button under the pointer, and SwiftUI drops
  the second and later clicks of a quick series on a button that didn't get the first.
- The side pane's toggle (`SidePaneToggle`, ADR 0194) is drawn the same way at the top trailing corner, so it never moves; the
  side panels' bars keep its room, and the Session's bar while no panel is open beside it (read from where the bar ends in
  the Layout, `TitleBar.layoutSpace`; its own buttons slide that much less).
- **Side panels** (ADR 0193): the side pane and Debug are content in a `SidePanel` (AppUI), which has the slide, the
  background, the resize edge, the width remembered as `<id>Width`, and "Not enough room" below its `minWidth` (280 pt; the
  content stays, hidden, at that width). `ToggleState.panel(id).open` opens one; those named in `remembering:` are kept as
  `<id>Open`. To add a panel: a `ComponentID`, a component whose view is a `SidePanel` around the content, a place in
  `default-layout.json`'s horizontal stack, and a menu item. Content must not keep its own width as state (a resize would
  redraw it on every frame): a `Layout` reads it, as the Files tab's `TreeSplit` does.
- **The side pane's tabs** (ADR 0194): `SidePaneTab.all` (AppUI) lists what a tab can be (a `ComponentID`, title, symbol,
  shortcut, why it's unavailable, view). `ToggleState.sidePane` (`SidePaneState`, Layouts) holds the tabs in the bar and
  the one showing; `show`, `toggle`, `close` and `closePane` are the only way to change them or to open the pane.
  `isShown(id)` is an object per tab, like `PanelState`. Kept as `sidePaneOpen`, `sidePaneTabs`, `sidePaneTab` and
  `sidePaneWidth` (the first and last start from the old `filesPanelOpen` and `filesPanelWidth`). A tab's view exists while
  it's in `built`: from when it first shows until it or the pane closes. `TabStack` puts the hidden ones below the pane's
  edge, clipped, at the size they last had, so they cost a resize nothing and their AppKit views get no clicks or
  drops. Work that only matters while a tab shows checks `isShown` (Changes' git runs and rereading, ADR 0196).
  `SidePaneTab.barTabs` says how a tab looks in the bar: `sideChat` is one tab to `SidePaneState` (one view, showing the
  active side chat) but draws one per open side chat, from `AppModel.sideChatTabs` (`SideChatTabs`, by Session).
  `shellTerminal` does the same for terminals (ADR 0197): `AppModel.shellTerminals` (`ShellTerminals`, by Session) holds
  them, `ShellTerminalPanel` shows the active one, and `SidePaneState.keep` puts the tab back in the bar, without showing it,
  for a Session whose shells still run.
  To add a tab: an entry in `SidePaneTab.all` and a menu item.
- **Maximizing the side pane** (ADR 0195): `SidePaneState.cover` (`PanelCover`). `wanted` is what was asked for; `SlidingPanel`
  follows it: `covering` lays the pane out from the Session panel's leading edge to its own trailing edge (`PanelCoveringKey` in
  `PanelRow`, whose widths stay as they were), a `PanelShift` moves it, and `settled` places the Session's panel below the
  window's edge once nothing of it shows. While covering, the pane draws what panels sliding at either side uncover, and its
  tabs keep clear of the window's controls when the sidebar is hidden. A panel that closes while maximized slides out over its whole
  width; `reset` follows when it's gone.
- **The rounded corner beside the sidebar** is `SidebarContainer`'s (`DetailCorner`), drawn over whatever panel is at the
  detail's leading edge, under its bar (`ContentPanelMetrics.barHeight`). A panel never draws its own.
- **The floating composer** (ADR 0200): `FloatingComposer` lies over the pane's content while `AppModel.composerFloats` (the pane
  maximized, on a tab with `SidePaneTab.floatsComposer`). It's a bar, or a second `ComposerView` while `ComposerDraft.floatingOpen`.
  Both composers show `AppModel.composerDraft`; only one follows typing (`acts`: the floating one while it's open), and only the
  Session's takes `composerInsert` and `composerPrefill`. `composerFocusRequest` opens the floating one, or ends the cover where
  there is none (`SidePane`). `ClickRegion` watches for clicks outside it: a view that belongs to it, such as the Picker, has a
  `ClickRegion.Marker` behind it. The code view gets `floatingComposerRoom` as a bottom safe area once the cover has settled.
- **Slides** (ADRs 0191, 0192, 0201): the sidebar and the side panels are `SlidingPanel`s, the sidebar from the leading edge
  (`ToggleState.sidebarSlides`). From its first frame a slide has the row laid out as at its
  end: `PanelRow` gives an opening panel its final width, and a closing one (`PanelLeaving`) no room, placing it past the edge. `PanelSlides` (in `ToggleState`) says how far out it still is, by the panel's index in its
  stack (`panelPlace`); `PanelSlides.laidOut` is the part that belongs to closing panels, so an
  effect's `travel` is always from "panels in" to "panels out", whichever of the two is laid out. `PanelShift` moves the
  panel, the Session's trailing controls and the environment card, `ColumnShift` the Session's column (by its leading edge),
  `FollowsSidebar` what's in the maximized side pane; a new tab with content at its leading edge needs it.
  An effect on something that animates its own size (the card showing or hiding) goes on a frame around it that doesn't, or it
  jumps to the new size's place at once. Nothing is laid out per frame. The Session's panel and bar draw past their edge while a panel opens (`overhang`), under
  the panel. Only `SlidesWithPanels` and `ColumnSlides` read the moving value (`PanelSlides.shift`), and apply the effects: a
  view that reads it itself is updated when a slide starts to move. `distance`, `laidOut` and `overhang` are observed apart
  from it, so any view may read them. `PanelRow` returns no
  alignment guides, or SwiftUI lays out every panel to look for one.
  Before the spring starts, `SlidingPanel` has the window lay out and draw the slide's end, or that work runs on the spring's time and
  the first frame jumps. The sidebar stays built while closed (`keeps`), past the window's edge and without the keyboard focus: its controls refuse it
  (`refusesFirstResponder`) until it opens, or Tab would go into them (`disabled` doesn't stop a `List`). A
  Session's panel under a maximized one keeps its width until the slide is over. Never put `allowsHitTesting(false)` on a sliding
  panel: it updated every row of the sidebar's list on every frame.
  Measure with a Workspace full of Sessions in the sidebar; an empty one hides most of the cost.
- Whether a `sidebar` container shows its sidebar lives in `ToggleState.sidebarVisible` (the bars' toggle and ⌘B flip
  it; ADR 0090). The Session's panel
  gets to the window's edge when the sidebar starts to slide out, so its bar reads where it is (`geo.frame(in: .global)`), not the toggle, to
  know whether it holds the room for the window's controls.

## Theme tokens

`Theme` holds colors (`palette`: `Palette`, the app's accent, Ink shades, text and Attention colors as hex
strings, ADRs 0089, 0097, 0098 and 0099 (with four text levels); other semantic colors fall back to system colors), spacing (`Spacing`: 2–32 on the 4 pt
grid, ADR 0075), corner radii (`Radius`: 6, 8, 10, 14, 22, 28, always continuous), the readable column width
(728, ADR 0087), the surface style (`surface`: `ink` or `system`) and ink's tone (`inkTone`: `dark` or `light`,
with the light colors in `lightPalette`, decoded onto `Palette.light`; ADR 0102), the reading and chrome sizes (`type`:
`Typography`, ADRs 0040 and 0075), the font families (`fonts`: `FontTokens`, chrome and reply, ADR 0089), small
control sizes (`controls`, ADR 0075), and the **spring**. Decoding is lenient: a missing token takes
`Theme.base`'s. `Theme.default` is the default preset, JetBrains Islands (ADR 0186): what views, tests and a new
install start with. The base alone is the Stone preset (id `default`, kept for saved choices).

**Theme presets** (ADR 0089): `ThemeStore` lists the bundled presets (`Resources/Themes/theme-<id>.json`) and the
user's (`<Application Support>/SmolCode/Themes/*.json`, FSEvents hot reload). A preset file is
`{"name": …, "theme": {…only the tokens it changes…}}`. The app applies the chosen one (UserDefaults
`themePreset`) on its own surface (`Theme.surface`: `ink`, or `system` for the macOS preset) in the Appearance's
tone (UserDefaults `appearance`: `dark`, `light` or `system`, ADR 0124; `Theme.resolved(tone:)` swaps in
`lightPalette` for light ink). The Appearance also sets `NSApp.appearance` (nil to follow the system), and
`SystemAppearance` observes the system's tone for Match system. `AppearanceMode.migrate` moves the old
`surfaceStyle` + `inkTone` settings once. The code theme (UserDefaults `codeThemePreset`, `inherit` by default, ADR 0125)
is another preset in the same tone, handed down as `codeTheme` in the environment (nil while it inherits) and kept
in `Theme.code`; `codeThemed()` makes it the `theme` of the Files panel and the Find in Files sheet, and
`SyntaxColors` keeps its code colors as a second table (`SyntaxScope.code`, falling back to the app's). The code
views' tone is their own (UserDefaults `codeAppearance`, `inherit` by default, ADR 0126): a code theme is made when
either setting differs, the app's preset in the code tone if only the tone does; `codeThemed()` sets its
`colorScheme`, and `CodeTextView` and the tree set their AppKit `appearance` from it. `SystemAppearance` reads the
system's tone from `AppleInterfaceStyle` (and its change notification) while the app's appearance is forced. The app mirrors the theme in `Theme.current` and rebuilds its views when it
changes. Code colors are `palette.syntax` (role → hex, ink only, ADR 0123): `Theme.current` copies them into
`SyntaxColors`, readable off the main actor, and `SyntaxPalette`'s dynamic colors read it when drawn. Bundled fonts (Geist, Geist Mono, JetBrains Mono, `Resources/Fonts`) are registered for the process on first use, or at launch by `BundledFonts.warmUp()`, which also draws a glyph of each
off the main thread, so the window's first frame doesn't pay for a font's first draw (ADR 0166).
How they're used is in [visual-design](../product/visual-design.md).

### The spring

```swift
struct SpringToken { var mass, stiffness, damping: CGFloat }
spring.animation(reduceMotion:)            -> Animation?           // SwiftUI interpolatingSpring
spring.caAnimation(keyPath:reduceMotion:)  -> CASpringAnimation?   // AppKit / Core Animation
```

- One token for the whole app, in physical terms, derived into both SwiftUI and Core Animation, so mixed
  AppKit/SwiftUI surfaces settle together.
- Returns `nil` when Reduce Motion is on (`NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`, which
  is observed by `MotionSettings`; `MotionSettings.animate` runs a change with the spring or instantly).
- The default token is slightly underdamped (mass 1, stiffness 320, damping 0.8 · 2√320 ≈ 28.6, so ζ = 0.8,
  ADR 0044): a small overshoot, settled in about 0.45 s. Call sites treat `nil` as "apply the change instantly". It's one switch for the app.
- Morphs between SwiftUI surfaces (the Picker growing from the composer, typed `/rev` becoming a Chip) use
  Liquid Glass `glassEffectID` inside a `GlassEffectContainer` (macOS 26, ADR 0022), animated with the same
  token.
- Row height changes in the transcript run `noteHeightOfRows(withIndexesChanged:)` inside an
  `NSAnimationContext` driven by the same token.

## Future seams (build none of it now)

- **An AppKit panel shell** ([ADR 0202](../decisions/0202-the-panel-shell-is-appkit.md), proposed, on `feat/appkit-panel-shell`): would replace the
  slides, `PanelRow` and Maximize described above.
- **Mods:** JavaScriptCore behavior mods with a capability manifest (`network`, `exec`, `readFiles`), where
  only declared APIs are bridged. Seam: commands (`CommandSource.mod`) and components are registries, so mods
  register into them like built-ins.
- **Web panel:** one optional, shared, lazily created WKWebView panel. Seam: it would be a component ID.
- **Agent contract:** generated AGENTS.md, a JSON Schema for Layouts, a `.d.ts` for the mod API, a `check`
  command, and a control socket plus CLI. Seam: the Layout schema is generated from code, and intents are a
  closed enum (`AppIntent`) that a socket can carry later.
