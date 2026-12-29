---
number: 0237
title: One transcript table shows every Session, recent ones are kept whole, and a Session opens where it was left
status: accepted
date: 2026-12-29
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/product/roadmap.md, docs/decisions/0012-memory-budget.md]
---
## Decision

- **The transcript's table and its cells stay when another Session is selected**: the coordinator goes on with the other
  transcript. Before, SwiftUI made a new table for each (`.id(ObjectIdentifier(transcript))`). What a cell remembers of a row is tied
  to the conversation and the row (`ShownRow`), no longer to the row's offset alone. What a row's view does late (an edit once the harness allowed it, a visual's height) is dropped when
  another transcript is shown.
- **The six transcripts left last are kept whole**: rows, recently decoded content, what was opened, measured heights. One is
  shown only if its file is still the conversation it read. Opened steps, and a prompt being edited, are so still there on return.
- **A Session opens where it was left**, to the point, while the app runs; also one no longer kept. Left at its end, or near
  it with new rows since, it opens at its end. A Session left further up stays there when new rows arrived.
  The place holds only in the conversation it was taken in: replaced by another at the same path, a Session opens at its end.
- **The selected Session's record changes with the selection**, no longer a moment later.

## Why

Switching is among the most frequent things done in the app. Building a table, its cells and their text views was the
largest part of a switch, and the views drew the last Session's record first, then everything a second time.

`perf switch`, Release, baseline and new in turn: a recent Session is there after 30 ms instead of 53
(four pairs on a busy machine: 29–46 against 51–72), the longest frame takes 25 ms instead of 40, CPU per switch is 55 ms instead of 83. In
rapid switching through 20 Sessions, more than are kept, 65 ms instead of 78, or 53 instead of 57 on a quieter machine. Frames that showed
another Session's rows: none, before 4–23 a run. The table is now ~4 ms of a switch; the rest is spread over SwiftUI's update of the window
around it (top bar, composer, menus) and Core Animation, with no single culprit. A Session read anew still shows one empty frame while its file is read.

## Replaces / alternatives considered

- **Keep a table per recent Session, hidden** (an editor's tabs): each holds its cells and text views, about 2 MB apiece, and the
  first visit gains nothing.
- **Keep places across launches**: later, if it's missed; an offset in a file that changed meanwhile needs checking.
