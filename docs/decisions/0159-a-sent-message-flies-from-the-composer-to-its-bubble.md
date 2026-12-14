---
number: 0159
title: A sent message lifts off the composer's field and flies to its bubble
status: accepted
date: 2026-12-14
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md]
---
## Decision

- Sending a typed message (not a slash command) starts a flight (`SendMorph`, AppUI): a ghost with the field's
  frame, corners and fill rises to where the pending prompt row lays out its bubble and becomes it on the one
  spring: frame, corners (to `PromptBubble.shape`'s), fill (field to the bubble's wash), the typed text fading
  in at the bubble's wrap width. When the spring settles the ghost goes and the real bubble shows.
- The composer is SwiftUI and the transcript an AppKit table, so the ghost is drawn by `SendMorphOverlay`, over
  the whole window and never hit-testable. The field's frame comes from SwiftUI's global space (the window's root
  measures from under the hidden title bar, so it's offset by the overlay's origin). The bubble reports its frame
  in its row's space (`SendMorphTarget.space`, the cell's hosting view), and AppKit places that cell in the window
  when the ghost takes off: SwiftUI's global frames inside a table cell don't follow the table's scrolling, and a
  cell's global space measures from the window's top edge, not under the title bar.
- The bubble reports in bursts while the table lays out (some transient, a zero-width pass): the ghost takes off
  24 ms after the last report of a burst, and turns toward a later one on the spring.
- The pending prompt row stays hidden while a flight is on, and so does the JSONL row of the last prompt when it
  replaces the pending one before the ghost lands (`SendMorph.hides`).
- A flight that never lands (a send that makes no prompt row) is dropped after 1.5 s, and nothing was drawn.
- Reduce Motion: no flight; the bubble appears as before.

## Why

@Dyqmin liked the environment card's morph (ADR 0158) and chose this over the bubble growing in place: the
message visibly goes from where it was typed to where it now lives.

## Deviations (review-notes)

- The ghost's text is what was typed, in the bubble's font. A prompt with quotes, code comments, `!` output or
  fenced code renders those differently in the real bubble, so the hand-over can show a small change for those.
