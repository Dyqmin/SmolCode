---
number: 0157
title: Dragging a panel's resize edge re-measures the transcript like a window's live resize, visible rows only
status: accepted
date: 2026-12-14
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md]
---
**Changed since** (noted 2026-12-28): when the drag ends only the rows on screen are re-measured, the others over the next frames (ADR 0159).

## Decision

- A drag on a `PanelResizeHandle` (the Files panel's and the side chat's leading edge, the Files tree divider)
  sets `PanelDrag.isActive` (AppUI) while it lasts and posts `PanelDrag.didEnd` when it ends or is cancelled.
- The transcript treats `PanelDrag.isActive` like `inLiveResize`: while the Session's panel narrows or widens
  below the readable column, only the visible rows are re-measured and the rest keep their old heights; on
  `PanelDrag.didEnd` every row is re-measured once, keeping the reading position, as after a window's live resize.

## Why

@Dyqmin saw the frame rate drop when dragging the edge between the Session and the Files panel, but only while
the Session's panel was narrower than the readable column. Above it the layout width is capped and nothing is
re-measured. Below it every drag step changed the layout width, and since a SwiftUI drag isn't an AppKit live
resize, the transcript took the non-live path: `remeasureAll`, every row measured (most through the SwiftUI
sizer) and the whole table's heights noted, on every frame.

## Replaces / alternatives considered

- **TextKit 2:** its viewport layout is lazy only inside one text view; the transcript is a table of rows that
  needs every row's height, most rows aren't text, and replies use `NSTextTable` and an `NSLayoutManager`
  subclass, which are TextKit 1 only. It belongs with "one text for the whole transcript" (ADR 0082), not here.
- **Off-screen heights scaled by the width ratio, a measurement-free `heightOfRow`, a custom virtualized
  document view:** larger changes; worth it only if the single re-measure at the end of a drag (or a window
  zoom) shows up as a hitch on very long sessions.
