---
number: 0057
title: Session and usage cards float beside the transcript
status: superseded by 0091
date: 2026-11-28
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md, docs/architecture/layouts.md, docs/product/glossary.md]
---
## Decision

Supersedes ADR 0056 (and the placement of ADR 0051, 0054, 0055). The readouts move into **Session cards**:
floating glass cards in the margin right of the readable column, top-aligned under the top bar.

- **Session card:** the folder (No folder for scratch folders; full path on hover), the Git branch, the model
  (the Session's `/model` choice, else the last reply's, shown as "Opus 5.5").
- **Usage card:** Context, 5h, Week, Cache (as chosen in Settings), one per row: label left, value right, a bar
  the card's width under it. Clicks work as before (Context: breakdown; 5h, Week: refresh).
- The cards show only when the window leaves room for them on both sides of the centered column (column + 48 +
  2 × 256 pt); otherwise they hide and nothing moves. Settings can turn them off.
- Layouts: `overlay` gains an optional `trailing` child (top-trailing, beside the column) and
  `floatingInsets.width`; the default Layout puts the new `sessionCards` component there. The composer is
  back to the text bar alone.

## Why

@Dyqmin: the bottom panel "breaks the idea of that transparent backdrop"; they showed another app's floating
cards on the right (machine, folder, branch) and asked to replicate them with model, branch and usage.

## Alternatives

- **Top bar readouts:** offered; @Dyqmin chose cards.
