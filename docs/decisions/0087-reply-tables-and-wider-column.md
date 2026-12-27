---
number: 0087
title: Tables in replies are open rows with hairlines at prose size, their columns sized by content; the readable column is 728 pt
status: accepted
date: 2026-11-30
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

Amends ADR 0040 (column width) and the table part of ADR 0082:

- **Readable column:** at most 728 pt wide (was 680), still centered with 24 pt margins.
- **Tables:** no card. Cells use the prose size (15 pt) with a semibold header. Every row but the last has a
  hairline under it (a 12% wash). Rows are padded `spacing.s` above and below. Columns are `2 × spacing.m`
  apart, and the first and last columns line up with the text around the table. Wrapped lines in a cell
  get half the prose line spacing.
- **Inline code wraps between parts:** a zero-width space goes before a `.` and after a `/`
  (`ReplyTextBuilder.codeBreaks`). Selection and Copy already skip zero-width spaces.
- **Column widths** (2026-11-30, was ADR 0088) are sized by content, the way a browser sizes an auto table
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

@Dyqmin compared the same reply side by side with the desktop app at the same window width. The desktop app's
column is about 730 pt. Its tables are open rows at text size with hairlines between them. Ours was a
13–14 pt grid on a card in a 680 pt column, so the cells were narrow, and code such as
`IApplication.RetrieveLicenseAgreementText` broke mid-name.

@Dyqmin saw lines overlapping in a table after the first version. A line holding only inline code is set in SF Mono
at 0.9 of the text size, which made it 19 pt tall instead of 21. With the tighter line spacing in cells,
its code chips ran into the next line's.

NSTextTable's automatic layout also split the width almost evenly between columns. A column of long
code paths wrapped mid-name while a column of short words had space to spare. The desktop app gives
that space to the column that needs it.

## Replaces / alternatives considered

- **Keep the card and only enlarge the text:** the card's padding takes width that the cells need.
- **Character wrapping for code:** this was the old behavior, and it splits identifiers.
- **Shrinking the chips:** this makes code chips in tables look different from the ones in prose.
- **Fixed column percentages:** these fit one table and fail the next.
