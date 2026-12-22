---
number: 0189
title: A transcript row that grows never moves what's on screen, and a reply's height is estimated from its text's length
status: proposed
date: 2026-12-22
decided-by: Claude
affects: [docs/architecture/read-model.md]
---
## Decision

- **While rows change height, a visible row that isn't one of them stays put** (`currentAnchor(changing:)`), not the top
  row whatever it is. The end is kept only when the transcript is exactly there, so a scroll that has just left it isn't
  pulled back.
- **A reply not decoded yet is estimated from the length of its text**: 24 pt plus 0.32 pt a byte at the readable width. The
  outline pass already reads that text and now keeps its length (`BlockHead.textLength`,
  `TranscriptOutlineBuilder.replyLengths`). A prompt counts as 110 pt, anything else as a collapsed tool run (36 pt).
- Rows are still measured only when they're shown.

## Why

@Dyqmin's recording of scrolling up through a Session showed the content jumping down by 100–400 pt in one frame, several
times, and the scroller's knob shrinking at the same moments. A row never shown counted as 44 pt. Scrolled into view at the
top, it grew to its real height with its *top* held in place, since it was the top visible row, which pushed down
everything the user was reading; and the document grew by as much.

On 512 replies of real Sessions the estimates add up to 60,600 pt, the real heights to 59,700 and the flat 44 pt to 22,500;
the error per row, added up, is 60 % smaller. The knob can still move a little: the estimate is off for single rows.

## Alternatives considered

- **Measuring every row in the background after a Session opens** (built first, 12184b2, then removed): an exact knob, but it
  decoded and laid out whole transcripts nobody might scroll, 0.3–0.6 s of CPU the first time, and needed a cache of
  heights across switches with rules of its own to stay right.
- **Estimating from the bytes between a row and the next:** no better than the flat 44 pt. Narration carries a signature of
  over 1 KB, and lines that show nothing sit between rows.
- **Only the anchor:** the content stays put, but the knob keeps shrinking as replies are shown.
