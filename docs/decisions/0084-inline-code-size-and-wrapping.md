---
number: 0084
title: Inline code in replies is monospaced at 0.9 of its text's size, and a wrapped span gets a chip per line around its glyphs
status: accepted
date: 2026-11-30
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md]
---
## Decision

Amends ADR 0066 for replies (the chip's color and corners stay):

- Inline code is SF Mono at **0.9 of the surrounding size**, on a half point (13.5 next to 15 pt prose;
  `ReplyTextBuilder.inlineCodeSize`), instead of the same size.
- A span that wraps gets **one chip per line, around its glyphs**: the chip ends at the span's last glyph on
  a line and starts at its first on the next, never running to the column's edge
  (`ReplyLayoutManager.glyphRects`). The selection is drawn with the same per-line rects, so it also stops
  at the space a line wraps at.
- The SwiftUI `InlineText` (Catch-up card, native reports) keeps the same size for now.

## Why

@Dyqmin compared with the desktop app: its inline code reads the same size as the text around it, and a
wrapped span leaves no shaded space at the end of the line. SF Mono at the same point size looks larger
than SF Pro (taller x-height, wider letters), and the chip was drawn from AppKit's enclosing rects, which
run to the line's end where a line wraps.

## Replaces / alternatives considered

- **Same size, condensed tracking:** narrower, but the x-height still stands out.
- **0.85:** close to the desktop app in width, but small next to 13 pt chrome text.
