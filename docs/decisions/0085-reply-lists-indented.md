---
number: 0085
title: Lists in replies are indented a gutter per level, with the marker drawn in the gutter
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
- Item spacing, bullet size and color are unchanged.

## Why

@Dyqmin compared with the desktop app, which indents lists like a browser does; ours put the bullet on the
paragraph edge, so lists didn't stand apart from the prose around them.

## Replaces / alternatives considered

- **Indent by one `spacing.ml` (16 pt):** too little room for numbers like `10.` and a visible gap.
- **The browser's 40 pt:** wide for a 680 pt column; 32 pt is on the 4 pt grid and close to the desktop app.
