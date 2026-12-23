---
number: 0201
title: A slide lays the row out as it will be at the end, closing too, and only then moves
status: proposed
date: 2026-12-23
decided-by: Claude (reported by @Dyqmin)
affects: [docs/architecture/layouts.md, docs/product/visual-design.md]
---
## Decision

Would amend ADRs 0191, 0192 and 0195. Not yet reviewed by @Dyqmin, who reported the two faults below.

- **Closing wraps the text at the start**, as opening did. The closing panel takes no room in the row (`PanelLeaving`), keeps its
  width and slides out over the Session, which has its new width already. Nothing changes width when the slide ends.
- **The Session's column moves with its leading edge**, not its center: the two widths may differ, and lines should start where
  they did. A wider column's end comes out from under the panel.
- **What's in the maximized side pane moves too** while the sidebar slides: a tab's content with the pane's leading edge, the
  floating composer half as far, the file list not at all.
- While a panel closes, the Session bar's buttons are drawn on the bar's shade: the longer title passes under them.

- **The layout is finished before the spring starts** (`finishLayout`). It used to run on the spring's time, so the first frame that
  moved had already jumped.
- **The closed sidebar stays built**, past the window's edge, once it has been open. Showing it again built its list from nothing.
- **A maximized pane's hidden Session wraps its text after the slide**, not at its start.
- **A closing panel takes clicks** until it's gone. With `allowsHitTesting(false)`, SwiftUI updated every row of the sidebar's list on
  every frame.

## Why

@Dyqmin recorded both faults. Closing a panel moved the chat in its narrow column, and the last frame gave it the wide one.
Maximized, the sidebar left an empty strip behind it until its slide ended, since only the pane's bar moved.

Then @Dyqmin still felt a lag after the click. Release, Files maximized over the long Session, 19 Sessions in the sidebar:

| | stall before it moves (median) | later dropped-frame gaps per slide | frames drawn |
|---|---|---|---|
| hide, before | 69 ms | 4.4 | 15 |
| hide, after | 49 ms | 1.1 | 27 |
| show, before | 65 ms | 1.2 | 25 |
| show, after | 37 ms | 1.6 | 26 |

Then the moving value was split from what a slide lays out (`PanelSlides`), so its start no longer updates every view that reads
the layout: about 7% fewer instructions per slide (1,672 M to 1,555 M). A profile after that: of about 40 ms of work before a
slide moves, SwiftUI's updates are half, wrapping the code 18%, the commit 17%, the transcript 8%.

## What it costs

- The closed sidebar keeps its memory and updates as if it were open.

- At the start of closing, the end of a wider column's lines is under the panel for a few frames.
- Turning a slide around wraps the text again.

## Alternatives considered

- **Fading the change of width at the end:** the lines would still break elsewhere, after everything had stopped.
- **Changing the width on every frame:** measured in ADR 0191, too slow.
- **Wrapping the code after the slide:** saves about 7 ms before it moves, and brings back the jump at the end.
- **Wrapping a covered Session only when it's uncovered:** moves that work from after a slide, where nothing waits for it, to before
  the restore's.
