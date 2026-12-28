---
number: 0161
title: While a resize goes on, the transcript's table knows every row's height and keeps it, but for the rows on screen
status: accepted
date: 2026-12-15
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/runners.md]
---
**Changed since** (2026-12-28): the table is reloaded only when more than the transcript's end changed. New lines, a turn starting
or ending: those rows are removed and inserted, and the table keeps every other height it knows (read-model.md). And the row kept in place is a visible one that isn't changing, not always the top one (ADR 0189).

## Decision

- **When a live resize starts** (`NSWindow.willStartLiveResizeNotification`, or the first frame of a drag on a panel's
  resize edge), the transcript's table is made to ask about every row's height (`rect(ofRow:)` every 100 rows: it asks
  about a stretch of about 200 around the one asked for), and what the user reads is put back in place.
- **Until it ends**, `heightOfRow` only looks heights up for any row but the ones the resize lays out (the rows on
  screen, `liveRows`) and the last rows: this width's height, else the old width's, else the estimate. Nothing else is
  measured, so no row above the screen changes height under a still scroll position. A row the table shows during the
  resize is measured then, as before, and its height is noted on the next turn of the run loop with the resize's
  anchor put back; a reload during the resize makes the table ask about every row again. Re-measuring stale rows
  (`remeasureStale`) waits until the resize ends, even one that keeps the width.
- **A reload** (the transcript changed: new lines while a turn runs, a turn starting or ending, a theme) keeps what
  the user reads in place when it isn't the end: NSTableView forgets every row's height on `reloadData` and estimates
  the rows it hasn't asked about again, so its clip view's origin then lands elsewhere (on the 600-turn Session, ~300
  rows away). Reading further up while a turn ran, the transcript jumped with every new line.
- **Any height noted for rows the table showed** (`flushHeights`) keeps what the user reads in place: the top row, or
  the end. The table prepares a little more than what's visible, and a row just above the screen that changed height
  moved everything below it.
- A row's height key is a value (`RowKey`), not a string, and `turnChanges(for:)` finds its row in a map kept per
  generation (`TranscriptModel.index(of:)`), not by searching every row.
- The resize bench reports where its worst step fell, the start of the resize and its first step, and with
  `-resizeBenchScroll F` the row at the top before and after; `scripts/dev/perf resize` takes any Session's ID in
  `RESIZE_SESSION`.

On a 600-turn Session (`make-fixtures --long DIR 600`, 2,400 rows), a 240-step live resize went from 19–47 ms a step,
with steps of 2–7 s, to 7.2 ms (1615 → 1115 pt) and 8.3 ms (1200 → 750 pt), the worst step 17–22 ms. Scrolled to 40 %
and 70 %, the row at the top stays where it was to the point, through a resize and through a new line arriving. Starting a resize on that Session costs ~18 ms instead of
~11 the first time after the transcript changes (the table asking about 2,100 rows), nothing more after.

## Why

NSTableView doesn't ask about every row's height: it asks about the first few hundred, estimates the rest from their
average, and asks about a stretch of rows only when it first needs it (a row's rect, tiling). Each answer moves every
row after it. In a long transcript a resize landed on such a stretch: rows that had been decoded (a row in the decode
cache is measured on demand) answered with real heights instead of the estimate, the document grew by tens of
thousands of points while the clip view kept its origin, and the table made views for what was then on screen — rows
from the middle of the transcript, each measured on the spot — before the resize's anchor was put back. Steps took
seconds, which is the window's edge trailing the pointer by hundreds of points. The 240-row bench Session never showed
it.

## Replaces / alternatives considered

- **Putting the anchor back after the table's layout** (in the scroll view's `tile`): the table makes the views for
  what's on screen while its frame changes, before that.
- **A height-free `heightOfRow` at all times** (every row an estimate until shown): rows scrolled into view would
  change height as they appear; a resize is the only time nothing else should move.
- **Asking about every row after each reload, outside resizes:** a few milliseconds on every transcript change while a
  turn streams, for a resize that may not come.
