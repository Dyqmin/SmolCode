---
number: 0136
title: Connectors are a chip in the Environment card like the folder and branch, and the card's icons share one column
status: accepted
date: 2026-12-09
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/product/glossary.md]
---
## Decision

Dominik asked for Connectors to follow the folder and branch pattern of the Environment card, and pointed out that the
card's icons weren't in one column.

- **Connectors chip**: "6 connectors ⌄" ("4 of 6 connectors" when some are off; "Connectors" before any status) with
  the plug icon, opening a popover with the folder's switches, Refresh, Manage… and the footnote (ADRs 0134, 0135).
  It replaces the row that expanded inside the card.
- **One icon column**: every row and chip of the card (this Mac, folder, branch, Changes, Connectors) puts its icon
  in a fixed-width slot (`CardIcon`, `spacing.ml` wide) at the same inset, with the same gap to its text
  (`CardRowButtonStyle.inset` / `.gap`, both `spacing.s + spacing.xxs`). Clickable rows and chips use
  `CardRowButtonStyle` (a wash on hover; Changes spans the card, chips hug their label).

## Why

Things that are picked in the card look and behave alike; aligned icons read as one list.

## Consequences

- The folder and branch chips no longer use the top bar's `BarButtonStyle`; Changes no longer uses `MenuRow`.
