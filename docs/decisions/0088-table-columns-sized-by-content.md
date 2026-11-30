---
number: 0088
title: Table columns in replies are sized by their content, and every line in a cell is as tall as a line of text
status: accepted
date: 2026-12-01
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md]
---
## Decision

Amends ADR 0087:

- **Column widths** are sized by content, the way a browser sizes an auto table
  (`ReplyTextBuilder.columnWidths`):
  - Each column gets at least its longest word (words split at spaces and the zero-width breaks in code).
  - Each column also gets its header's full width, as long as all the headers fit.
  - The rest of the space goes to columns in proportion to how much longer their text is than that
    minimum, so the widths fill the readable column.
  - Widths and the space between columns are percentages of the readable column, so a narrower window
    scales the table down instead of overflowing it.
- **Line height in cells:** every line in a cell is at least as tall as a line of prose
  (`minimumLineHeight`).

## Why

@Dyqmin saw lines overlapping in a table after ADR 0087. A line holding only inline code is set in SF Mono
at 0.9 of the text size, which made it 19 pt tall instead of 21. With the tighter line spacing in cells,
its code chips ran into the next line's.

NSTextTable's automatic layout also split the width almost evenly between columns. A column of long
code paths wrapped mid-name while a column of short words had space to spare. The desktop app gives
that space to the column that needs it.

## Replaces / alternatives considered

- **Shrinking the chips:** this makes code chips in tables look different from the ones in prose.
- **Fixed column percentages:** these fit one table and fail the next.
