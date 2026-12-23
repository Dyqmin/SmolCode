---
number: 0192
title: The sidebar is a panel of our own, not a NavigationSplitView column
status: superseded by 0202
date: 2026-12-22
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/product/visual-design.md, docs/product/principles.md]
---
## Decision

- **`SidebarContainer`** draws the Layout's `sidebar` node: a `PanelRow` with the sidebar as a `SlidingPanel` at the
  leading edge, then the rest. It slides like Files and the side chat (ADR 0191), and the Session's title moves to its
  place beside the window's controls meanwhile. The Layout file format doesn't change.
- **Its width** is ours: 280 pt at first, 220 to 480, remembered (`sidebarWidth`), dragged with the same handle as the
  other panels.
- **System style:** the sidebar's material is a view of ours (`SidebarMaterial`), the same as the bars beside it. No
  line between the sidebar and the Session in any style.
- The panel code (`SlidingPanel`, `PanelResizeHandle`, `PanelDrag`) moves from AppUI to Layouts.

## Why

@Dyqmin wants every panel under our control. The split view had to be worked around: a divider that can't be turned
off (a line was drawn over it), positions reported at twice their place, columns that moved about 3 frames after the
toggle, and no say in how the sidebar comes and goes. Slides of Files and the side chat measured the same with it and
without it.

## What it costs

The system no longer brings its own changes to sidebars, nor a divider that VoiceOver can move.
