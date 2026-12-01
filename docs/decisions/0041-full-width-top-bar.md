---
number: 0041
title: A full-width top bar drawn by the app replaces the window toolbar
status: superseded by 0090
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

The window hides the system title bar (`.windowStyle(.hiddenTitleBar)`) and the app draws its own **top bar**
across the full width of the window, sidebar included: a `topBar` Layout component, the first child of the
default Layout's vertical `stack`, above the `sidebar` container.

- Height 32 pt, so the traffic lights sit centered in it; 72 pt of leading room for them.
- Leading: sidebar toggle (⌃⌘S), New Session menu, then the jump bar `Workspace › Section › Session` on
  **one line**, followed by the Session's state (Attention state · branch · billing path) in `tertiary` 12 pt.
  The Session segment is `primary` medium; the others `secondary`. No segment symbols, except the tray for
  Unsorted.
- Trailing: MCP servers, Changes, Terminal. Every control is a small plain icon (13 pt, `secondary`) with
  a 6 pt hover wash (`BarButtonStyle`): no glass capsules.
- The bar is opaque (black on ink, the window background on system) with a 0.5 pt hairline below, and
  draws above the split view. Its background drags the window; a double click zooms.
- Whether the sidebar shows lives in `ToggleState.sidebarVisible`; the `sidebar` container binds it to its
  column visibility and drops the system sidebar toggle.

## Why

In the system toolbar the jump bar only had the detail column's width: Workspace names were truncated, the
two-line jump bar didn't line up with the toolbar buttons, and the glass capsule buttons drew more attention
than the content. Yaak's bar shows the cleaner shape: one line, full width, small plain icons.

## Consequences

- The transcript no longer scrolls under a toolbar; it starts below the bar (`safeTop` is 0).
- A user Layout without `topBar` has no jump bar or Session actions (the menus and shortcuts still work).
- The bar is app-drawn, so it doesn't get the system toolbar's customization or overflow menu.
