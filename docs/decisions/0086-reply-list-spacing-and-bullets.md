---
number: 0086
title: Lists in replies are tight inside and stand apart outside; bullets are dots in the text's color
status: accepted
date: 2026-11-30
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md]
---
## Decision

Amends ADR 0085 (indent unchanged):

- **Spacing:** items of a list are `spacing.xs` apart (plus the line spacing), not a block gap; the block
  after a list gets a `spacing.s` more than the usual block gap. Lines inside an item keep the prose line
  spacing.
- **Bullets:** a dot about a third of the text's size (5.5 pt next to 15 pt prose,
  `ReplyTextBuilder.bulletDiameter`) in the text's color, centered on the x-height; filled at the first
  level, a 1 pt ring below it. Numbers are in the text's color; checkboxes stay glyphs in `secondary`.

## Why

@Dyqmin compared with the desktop app: its list items sit close together with more room around the list,
and its bullets are larger and in the text's color. Ours spaced items like paragraphs and drew a small,
dimmed `•`.

## Replaces / alternatives considered

- **A `•` glyph at a larger size:** its size and position depend on the font; a drawn dot is exact.
- **Squares for a third level:** browsers do it; two shapes are enough to tell levels apart.
