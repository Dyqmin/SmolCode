---
number: 0189
title: A transcript row that grows never moves what's on screen, and a reply's height is estimated from its text's length
status: accepted
date: 2026-12-22
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md]
---
## Decision

- **While rows change height, a visible row that isn't one of them stays put** (`currentAnchor(changing:)`), not the top
  row whatever it is. The end is kept only when the transcript is exactly there, so a scroll that has just left it isn't
  pulled back.
- **A reply not decoded yet is estimated from the length of its text**: 24 pt plus 0.32 pt a byte at the readable width. The
  outline pass already reads that text and now keeps its length (`BlockHead.textLength`,
  `TranscriptOutlineBuilder.replyLengths`). A prompt counts as 110 pt, anything else as a collapsed tool run (36 pt).
- Rows are still measured only when they're shown (changed 2026-12-29, below: or shortly before).
- **Extended 2026-12-29: a prompt or reply is estimated from what it shows**, part by part. The outline counts it once
  (`RowShape`): the text's lines wrapped at five lengths, so any column's number is worked out without reading the text again,
  its empty lines, a prompt's fenced code (cut as the bubble cuts it, `PromptFences`) and its cards. Excerpts, commented code
  and shell output count as the few lines the views cut them to. The files a reply changed are exact: their number times a
  line's height. An empty line is as tall as another in a prompt and nothing in a reply's Markdown; Chinese, Japanese, Korean
  and emoji count twice; a prompt's bubble is narrower than the column.
  A flat 110 pt for prompts was the largest error left: pasted texts are tall (one of 18,000 pt moved the knob by a quarter of
  its track). Over the 4,800 rows of ten long Sessions, at 900, 600 and 450 pt, the rows of no screen scrolled change the
  document's height by more than 2.7 %, too tall and too short cancelling out. Not modelled: tables, a reply's code blocks and visuals.
  To fit it again (a new font or spacing), `RowEstimateReport` lists the rows furthest off in the transcripts it's given;
  `RowEstimateTests` holds a case of each part to 60 pt or 20 %.
- **Extended 2026-12-29: what stays put has its own height already**, and is on the side the scroll came from: the lowest
  measured row when scrolling up, the highest when scrolling down, or the one just out of view when only new rows are on
  screen. A fast scroll shows several new rows at once, measured one after another; holding one still to be measured moved
  what was being read by hundreds of points. If rows turn out so much shorter that the view is past the end, it goes back to
  the end. The place no longer depends on the estimates: made a hundred times too small or too large, they move nothing on
  screen (`wildlyWrongEstimatesMoveNothingOnScreen`).
- **Extended 2026-12-29: the next few rows of a scroll are measured before they're shown** (`TranscriptRowsAhead`): at most 8 rows
  past the screen, in the scroll's direction, after a frame was committed, each started only with 5 ms left before the next one, by the
  display's own clock, which runs only while the user scrolls. Not while the transcript bounces at an end, or has rows the table hasn't heard of.
  Decoded, built, measured and shown in one frame, a row took longer than the 8 ms a 120 Hz display gives. It isn't the background measuring
  turned down below: that went through whole transcripts nobody might scroll.
- **Extended 2026-12-29: while the transcript scrolls no other row shows its action bar, and the pointer keeps its look**, until it rests for a
  tenth of a second. A bar that shows already stays with its row. The rows slide by
  under it, and each showed its action bar for a moment, which took a frame or two; and to set the pointer's look AppKit asked the window
  server on every frame which window it's over, 3 ms of waiting. So hovered rows show their bar once the scroll rests, a bar is only its room
  until it first shows (hidden ones took a millisecond of the frame that brought the row on screen), and the window's cursor rects are off meanwhile. They're the
  window's, so the pointer keeps its look over the panels too while a scroll still runs.
  With both and the rows above, trackpad-like events at 4,000 pt/s with the pointer over the text miss at most one frame in 600, where 7 to 17 %
  were missed; at 12,000 pt/s about 1 % onto new rows and none back, where it was 37 to 44 %; for a quarter less CPU time (`scripts/dev/perf wheel`,
  Release, 120 Hz, two Sessions).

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
- **AppKit rows, or a document view of our own, for smooth scrolling** (2026-12-29): not needed. Measured with cells that hold only a native text
  view, without bubbles, bars or hover, a scroll takes at most 30 % less CPU time than with the SwiftUI rows, which miss no frame either.
- **Tried for the same, and no frame fewer was missed once the above was in** (2026-12-29): text drawn in larger chunks (more missed), markers and code cards
  drawn from cached lines, tracking areas kept instead of made again, no safe areas (2 to 3 % less CPU) and no constraint updates (6 %) in the cells'
  hosting views, long replies measured in steps, and telling the table about measured rows later or less often.
