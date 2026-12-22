---
number: 0191
title: The panels beside the Session slide in and out at their final width; what's finished moves, nothing is laid out per frame
status: proposed
date: 2026-12-22
decided-by: Claude
affects: [docs/architecture/layouts.md, docs/product/visual-design.md]
---
## Decision

Amends ADR 0101 (the side chat opened without animation, as did Files).

- **Files and the side chat slide** in from the window's trailing edge and out again, on the app's spring. A slide ends
  where the spring first arrives (~0.23 s), so its overshoot never shows a gap. Reduce Motion: at once, as before.
- **One layout, then only movement.** During a slide the row is laid out as if the panel were all the way in: opening
  wraps the transcript once at the start, closing wraps it once at the end. Until then the finished pieces move
  (`PanelSlides`, `PanelShift`, `ColumnShift`): the panel and the Session's trailing controls all the way, the
  Session's column half as far, the environment card's room counted in.
- **`PanelRow` answers that it has no alignment guides.** Without that, SwiftUI placed (and laid out) every panel to
  look for one, on every frame.
- The transcript's catching up on row heights waits while a panel slides, as in a live resize.
- `scripts/dev/perf slide` measures it (`-panelBench`, and the frame log's `panel` lines).

## Why

@Dyqmin asked for panels that move as Antigravity's do. ADR 0101 dropped the animation because a changing width laid
out the whole transcript again on every frame.

On the 600-turn Session (Release, 120 Hz), changing the width per frame took 30–60 ms a frame while moving, also on the
live resize path. Moving finished pieces took about 30 ms with Files, nearly all of it the alignment guides; without
them the frames of the movement take 8 ms, with a dropped one now and then. The first frames are longer: 50–80 ms to
add a panel and wrap the text, before anything moves, and about 45 ms at the end of closing.

## Alternatives considered

- **Changing the Session's width on every frame:** measured, too slow (above).

Open: the terminal's surface moves half as far, like the column, though it starts at the leading edge. The sidebar still
appears at once. A plain row instead of `NavigationSplitView` measured the same, so a container of our own is possible.
