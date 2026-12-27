---
number: 0085
title: Lists in replies are indented a gutter per level, tight inside and apart outside, with the marker drawn in the gutter
status: accepted
date: 2026-11-30
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md]
---
## Decision

- A list item's text starts one **list gutter** (2 × `spacing.ml`, 32 pt) in from the paragraph edge per
  level (`ReplyTextStyle.listIndent`); wrapped lines hang under the text.
- The marker is drawn in the gutter (ADR 0083: drawn, not text): a bullet or checkbox a `spacing.s` in from
  the gutter's start, a number right-aligned a `spacing.s` before the text, so `9.` and `10.` line up.
- **Spacing** (2026-11-30, was ADR 0086): items of a list are `spacing.xs` apart (plus the line spacing), not a block gap; the block after a list
  gets a `spacing.s` more than the usual block gap. Lines inside an item keep the prose line spacing.
- **Bullets** (the same): a dot about a third of the text's size (5.5 pt next to 15 pt prose, `ReplyTextBuilder.bulletDiameter`) in the text's
  color, centered on the x-height; filled at the first level, a 1 pt ring below it. Numbers are in the text's color; checkboxes stay glyphs in
  `secondary`.

## Why

@Dyqmin compared with the desktop app, which indents lists like a browser does; ours put the bullet on the
paragraph edge, so lists didn't stand apart from the prose around them.

Its list items also sit close together with more room around the list, and its bullets are larger and in the text's color. Ours spaced items like
paragraphs and drew a small, dimmed `•`.

## Replaces / alternatives considered

- **Indent by one `spacing.ml` (16 pt):** too little room for numbers like `10.` and a visible gap.
- **The browser's 40 pt:** wide for a 680 pt column; 32 pt is on the 4 pt grid and close to the desktop app.
- **A `•` glyph at a larger size:** its size and position depend on the font; a drawn dot is exact.
- **Squares for a third level:** browsers do it; two shapes are enough to tell levels apart.
