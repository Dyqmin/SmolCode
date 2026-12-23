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

## Why

@Dyqmin recorded both faults. Closing a panel moved the chat in its narrow column, and the last frame gave it the wide one.
Maximized, the sidebar left an empty strip behind it until its slide ended, since only the pane's bar moved.

## What it costs

- At the start of closing, the end of a wider column's lines is under the panel for a few frames.
- Turning a slide around wraps the text again.

## Alternatives considered

- **Fading the change of width at the end:** the lines would still break elsewhere, after everything had stopped.
- **Changing the width on every frame:** measured in ADR 0191, too slow.
