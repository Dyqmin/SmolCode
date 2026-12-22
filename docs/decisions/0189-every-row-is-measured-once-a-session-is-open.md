---
number: 0189
title: Every transcript row is measured shortly after a Session opens, and a row that grows never moves what's on screen
status: proposed
date: 2026-12-22
decided-by: Claude
affects: [docs/architecture/read-model.md]
---
## Decision

- **Rows never shown are measured too**, not only when they're scrolled into view. 0.3 s after a Session opens (or the
  column's width, the theme or a pull request's title changed), every row without a height is queued, nearest the reading
  position first, and measured in the slices ADR 0159 introduced for stale heights (about 4 ms a turn of the run loop).
  The table is first made to ask about every row (as in ADR 0161), so its own guesses are gone.
- **A row measured this way isn't kept decoded** (`TranscriptModel.withContent`): the 200 decoded rows stay the ones shown.
- **While rows change height, a visible row that isn't one of them stays put** (`currentAnchor(changing:)`), not the top
  row whatever it is. The end is kept only when the transcript is exactly there, so a scroll that has just left it isn't
  pulled back.
- **Measured heights are kept in memory for the last 8 transcripts** (`KeptHeights`), used again when the file hasn't been
  rewritten and the width, theme and pull request titles are the same. A switch makes the model and the table anew.

Amends ADR 0159 and 0161: "every other height is an estimate until shown" now holds for a second or so, not for good.

## Why

@Dyqmin's recording of scrolling up through a Session showed the content jumping down by 100–400 pt in one frame, several
times, and the scroller's knob shrinking and sliding away at the same moments. A row never shown counted as 44 pt. Scrolled
into view at the top, it grew to its real height with its *top* held in place, since it was the top visible row, which
pushed down everything the user was reading; and the document grew by as much.

Measured in a test that scrolls up 40 pt a step: jumps of 44–660 pt before, none after. Release builds, same sitting: missed
frames scrolling new rows 17.5 → 16.6 %, longest frame 60 → 26 ms; a Session switch shows its rows in 92 → 81 ms with
154 → 168 ms of CPU. The first time a Session is shown costs about 0.3–0.6 s of CPU more (160–240 rows), in slices.

## Alternatives considered

- **Only the anchor:** the content stays put, but the document still grows as it's read, so the knob keeps slipping.
- **A better estimate from a line's length:** wrapping, code, tables and tool runs make it wrong by enough to see, and the
  document would still change height under the knob.
- **Measuring everything before the Session shows:** a long Session would take seconds to open.
