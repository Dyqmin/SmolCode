---
number: 0193
title: Every panel beside the Session is a SidePanel, opened by its ID and placed by the Layout
status: accepted
date: 2026-12-22
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/architecture/files.md, docs/architecture/process-lifecycle.md, docs/product/visual-design.md, docs/product/glossary.md]
---
**Changed since** (noted 2026-12-28): the sliding is done by the AppKit shell, not `SlidingPanel` (ADR 0202).

## Decision

Amends ADRs 0112, 0191 and 0192.

- **Two roles.** The Session is the primary panel (the Layout's `panel` node): always there, takes what's left. The
  others are side panels: they open and close, slide, and keep a width of their own.
- **`SidePanel`** (AppUI, a SwiftUI container, no new Layout node) holds everything about the window: the slide, the
  background, the resize edge, the remembered width, narrow windows. Files, the side chat and Debug are content inside
  it and still decide themselves when they're available. The sidebar keeps `SidebarContainer`, whose look differs, on
  the same `SlidingPanel`.
- **Open or closed is kept by component ID** (`ToggleState.panel(id)`), one observable object per panel, so opening
  Files doesn't redraw what reads the side chat's state. Only Files is remembered between launches, as before.
- **The order of slides comes from the Layout** (`panelPlace`, the child's index in its stack), not from numbers in code.
- **Narrow windows:** every side panel, and the sidebar, gives way (0 to its width), so the row never overflows. A
  panel first gets the 280 pt that make it usable, the trailing one first; then they share the rest evenly. Below that
  it says "Not enough room" and keeps its content, hidden, at one width.
- **Debug is in the default Layout** like the others, with a bar of its own. It was wrapped around the Layout by hand.

## Why

@Dyqmin wants to add panels without copying window code, and one place that keeps the slides and resizes fast. Each
panel put the same pieces together by hand. The Files panel also kept its exact width as state, so a resize redrew it
on every frame; now state changes only when it crosses 280 pt, and `TreeSplit` reads the width while laying out.

## What it costs

A user's Layout file that doesn't name `debugPanel` has no Debug panel, as with every other component.

## Alternatives considered

- **The Session in the same container:** it would turn nearly all of it off.
- **A `sidePanel` Layout node:** a schema change, and panels would lose their say in when they're available.
- **A list of panels that makes their menu items:** they sit in different menus, with different rules and side effects.
- **An even share with no usable width:** Files and the side chat in a medium window would both say "Not enough room".
