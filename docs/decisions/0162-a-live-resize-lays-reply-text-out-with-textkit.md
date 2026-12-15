---
number: 0162
title: A live resize lays reply text out with TextKit, as at any other time; the Core Text path is removed
status: accepted
date: 2026-12-15
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md]
---
## Decision

ADR 0160 is reversed, except its last point.

- **No Core Text path.** While a live resize (or a panel edge's drag, ADR 0157) changes a reply's width, TextKit lays
  its text out at the new width, as ADR 0159 has it: the visible text view's own layout gives the row's height
  (`heightInView`), and the view has nothing left to lay out when it gets that width. `ReplyFastText` and its tests are
  gone, and so is `DrawnText`: list markers, code card labels and the composer's placeholder are drawn as strings again.
- **Kept from ADR 0160:** the transcript's table is never wider than the readable column with its margins; wider, it's
  centered by content insets, so a resize there moves the clip view's bounds and no row.

Measured with `scripts/dev/perf resize` (Release, a 240-step live resize, ms a step), both builds in one sitting, with
the Core Text path → without: the bench Session, window 1615 → 1115 pt, 7.6–7.7 → 8.5–8.7; 1200 → 750 pt (text
reflowing on every frame) 8.6–8.8 → 10.0–10.2, steps over 8 ms 171–180 → 203–205 of 240; the 600-turn Session,
1200 → 750 pt, 8.7–8.8 → 10.2–10.3. The start of a resize is cheaper without it (10–11 → 4–6.5 ms; 18 → 12 ms on the
600-turn Session: nothing is typeset), its end about a millisecond dearer.

## Why

Dominik, passing on a review of the change: the Core Text path was about 1,200 lines (the engine, its hookup in the
text view, and 597 lines of tests that existed only to keep it matching TextKit) for 1–1.5 ms a frame, and only while
a window edge is dragged. It was a second layout and drawing engine: every later change to how replies are
built or drawn would have had to be made in both, or text would jump or look different mid-resize, and it already drew
links' underlines and strikethroughs differently. The fixes that mattered stay: ADR 0159's per-frame work and ADR
0161's row heights.

What's given up: TextKit lays a reply's whole text out again at each new width, about 0.4 µs a character (~2 ms a
frame for a 5,000-character reply), so a long reply on screen costs more while a window edge is dragged.

## Replaces / alternatives considered

- **Keeping it, guarded** (refusing text with an attribute it doesn't know, so a new decoration falls back to TextKit
  instead of vanishing mid-drag): less risk, the same size and upkeep.
- **Keeping only `DrawnText`** (labels typeset once, not on every draw): lines cached in globals under keys built on
  every draw, for part of a reply's redraw.
- **Dropping only its tables:** about 150 lines fewer; the engine and its tests stay.
