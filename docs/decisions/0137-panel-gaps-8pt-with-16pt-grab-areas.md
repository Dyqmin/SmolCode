---
number: 0137
title: The gaps between panels are 8 pt everywhere, each centered on its resize edge with a 16 pt grab area
status: superseded by 0190
date: 2026-12-09
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/product/visual-design.md]
---
## Decision

Dominik found the resize edges between panels hard to hit, and the gaps uneven: 16 pt between the sidebar and the
Session's panel (the sidebar's own `s` inset plus the Layout's leading `s`), 12 pt (`spacing.m`) between the Session,
the Files panel and the side chat. After trying 4/8 and 6/12 pt (gap/grab area), he settled on 8/16.

- **`spacing.panelGap`** (`s`, 8 pt) is the one gap between the sidebar and the Session, the Session and the Files
  panel, and the Files panel and the side chat. `Spacing` derives it (no new token on the scale, ADR 0075), and a
  Layout file can name it (`"spacing": "panelGap"`), which the default Layout does (`padding "none m m none"`), so
  the value lives in one place.
- **Each gap is centered on its resize edge.** Beside the sidebar, half of it (`panelHalfGap`) is the sidebar's: its
  cards and rows end that far before the split view's divider (`SessionListView` runs `s - panelHalfGap` past the
  column's trailing edge, since the column insets its rows by `s` on both sides), and the `sidebar` container pads
  its detail the other half while the sidebar shows, `s` from the window's edge while it's hidden (as before).
- **`spacing.panelGrab`** (`ml`, 16 pt) is how wide `panelResizeEdge(width:range:)` makes the handle at a panel's
  leading edge (Files, side chat), centered on the gap, so it reaches 4 pt into the panels on both sides. The
  sidebar's divider is the system's, with its own grab area; the Files tree's divider keeps its `s` handle.
- The top bar's title keeps its place over the Session's panel: its leading part is as wide as the sidebar plus
  `m - (s - panelHalfGap)`.

## Why

The panels read as one surface with even seams, and the place to grab is wider than the seam you see, as in Xcode
and Finder. 4 and 6 pt brought the rounded corners too close together.

## Consequences

- The grab areas overlap the panels' edges by 4 pt; at the Session's trailing edge that touches the transcript
  scroller's outer pixel.
- The handles are placed for `panelGap` whatever spacing a custom Layout gives its stack.
