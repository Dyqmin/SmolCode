---
number: 0160
title: While a resize goes on, reply text is wrapped and drawn with Core Text, typeset once per paragraph and laid out exactly like TextKit
status: superseded by 0162
date: 2026-12-15
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/runners.md]
---
## Decision

- **`ReplyFastText`** lays a reply's text out with Core Text: each paragraph typeset once (`CTTypesetter`), then
  only wrapped again at a new width. Its lines land exactly where TextKit 1 puts them (`ReplyLayoutManager`, no line
  fragment padding): as many clusters as fit (a line exactly as wide as the room fits), spaces at the end left to hang
  (the thin spaces around inline code too), then back to the last place `NSAttributedString.lineBreak(before:)` allows
  a break, TextKit's own rule (with none after the line's start, the line breaks where the text stopped fitting);
  each line as tall as its fonts' rounded ascenders and descenders plus the line spacing, paragraph spacing above
  (none at the text's top) and below (no line spacing after the text's last line). It draws what the text view draws
  with `ReplyLayoutManager` (cards, chips, quote bars, rules, list markers, links in the link color). Tables too: each
  cell's text where `NSTextTable` puts it (asked once per cell shape at each width: column, width, padding, borders),
  each cell from where the one before it ends, each row as tall as its tallest cell (its padding and its share of a
  collapsed border below). Where a span (an inline code chip) starts and ends on a line comes from its glyphs'
  positions and advances: `CTLineGetOffsetForStringIndex` walks the line's clusters at every call (most of a long
  reply's drawing), and puts a zero-width space that ends a line, which has no glyph, at offset 0 (a chip that wrapped
  there shrank to a sliver). Text with an attachment
  (the PR glyph) or a block inside another (a table in a list) isn't handled; TextKit lays it out as before.
- **While a live resize (or a panel edge's drag, ADR 0157) changes a reply's width**, its text view draws with
  `ReplyFastText` and TextKit lays nothing out: its container keeps the old width until the resize ends, and takes the
  new one on the next turn of the run loop (not in the frame that ends the resize). The transcript sizes the reply's row from the same layout (`heightInView`). Not for a view with a
  selection or fading text (ADR 0138), and a view whose text changes or which leaves the window goes back to TextKit.
- `ReplyFastTextTests` checks the layout line for line against TextKit (characters, line fragment and used rects,
  baselines, heights) for every block the builder makes, real-sized replies, Polish text, emoji, long words and
  tables (one after another, first and last in the text, with wrapping cells, chips and links) at widths 180–760 pt,
  and the drawing, a table included, pixel for pixel. The known differences, only while a resize goes on: Core Text
  draws a link's underline a point lower and a strikethrough a point longer.
- Labels drawn in AppKit views (list markers, code card labels, the composer's placeholder) are Core Text lines made
  once per string, font and color (`DrawnText`), drawn where string drawing put them, pixel for pixel.
- The transcript's table is never wider than the readable column with its margins: wider, it's centered by content
  insets, so a resize there moves the clip view's bounds and no row.

On the Session with real-sized replies (`make-fixtures --long`), a step of a 240-step live resize (window 1615 →
1115 pt) went from 8.1 to 7.1 ms, and from 9.8 to 8.3 ms with text reflowing on every frame (1200 → 750 pt). With
tables handled too, on the bench Session (`--markdown`, a table in many replies) a step went from 7.8 to 7.0 ms and
from 9.4 to 8.0 ms, and the steps over 8 ms from 110 to 29 and from 204 to 91 of 240.

## Why

After ADR 0159 the largest single cost of a step that reflows text was TextKit: about 0.4 µs a character to lay a
reply out again at a new width, since TextKit 1 (and TextKit 2) shape every paragraph again each time; a 5,000-character
reply took ~2 ms a frame. Wrapping kept Core Text typesetters takes ~0.15 ms. Building the whole reply view on Core
Text (selection, links, accessibility, the fade) was more than the resize needs: TextKit keeps all of that and only
stops laying out while the width changes.

## Replaces / alternatives considered

- **TextKit 2:** no faster at a new width (2.3 vs 1.9 ms for the same reply), no `NSTextTable`.
- **TextKit 1 laying out only the visible part** (non-contiguous layout): half the work at best, and a reply pinned at
  its end needs its whole layout above the visible part anyway.
- **Reflowing only every few points during a resize:** the frames that reflow stay slow, so the resize stutters.
- **Matching TextKit's underline** (drawn with AppKit's string drawing): it puts it where Core Text does; TextKit's
  layout manager has its own offset and gaps around descenders. Left as the one visible difference.
