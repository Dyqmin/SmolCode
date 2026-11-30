---
number: 0087
title: Tables in replies are open rows with hairlines at prose size; the readable column is 728 pt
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

## Why

@Dyqmin compared the same reply side by side with the desktop app at the same window width. The desktop app's
column is about 730 pt. Its tables are open rows at text size with hairlines between them. Ours was a
13–14 pt grid on a card in a 680 pt column, so the cells were narrow, and code such as
`IApplication.RetrieveLicenseAgreementText` broke mid-name.

## Replaces / alternatives considered

- **Keep the card and only enlarge the text:** the card's padding takes width that the cells need.
- **Character wrapping for code:** this was the old behavior, and it splits identifiers.
