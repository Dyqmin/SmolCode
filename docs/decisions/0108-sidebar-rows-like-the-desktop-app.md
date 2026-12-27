---
number: 0108
title: Sidebar rows like the desktop app, collapsible Sections, and time left instead of pace in Plan usage
status: accepted
date: 2026-12-03
decided-by: Claude, accepted by "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/workspaces.md, docs/product/glossary.md]
---
**Changed since** (noted 2026-12-28): Session rows have two lines (ADR 0180), and Plan usage is one line per limit (ADR 0207). Collapsible Sections hold.

## Decision

Like the desktop app's sidebar:

- **Row:** the title starts at the left edge, the forks chevron (only on a Session with forks) right after it,
  and the cache ring with the Attention dot at the end. The branch symbol and fork count are gone (the count is
  in the chevron's tooltip). A title too long fades out at its end instead of an ellipsis (`FadingTitle`).
- **Forks** are indented rows under the original, not a `DisclosureGroup`: the List's own disclosure triangle
  sat left of the row and vanished on the selected fill.
- **Hover:** a faint wash on any row; on the selected row, the selection fill lifts a little.
- **Sections collapse** from their header (name and a chevron after it). Collapsed Sections are kept in the
  app's defaults, never in `~/.claude`.

Plan usage drops "under pace" / "over pace": the bar's pace mark already shows it. Its place shows the time
left until the reset ("2h 14m left", "3d 4h left"), which the absolute time beside it ("Resets Fri 00:40")
makes you work out.

## Why

The user asked for the desktop app's sidebar look and found the pace label noise.
