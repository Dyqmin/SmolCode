---
number: 0058
title: The Context row names the window and opens the breakdown directly
status: accepted
date: 2026-11-28
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md, docs/product/visual-design.md]
---
## Decision

Narrows ADR 0051 and 0057. The Usage card's Context row reads "Context 1M" or "Context 200K" (the model's
window) with the share used. Clicking it opens the `/context` breakdown at once; the intermediate popover
(tokens, window, compactions) is gone. Tokens, an assumed window and past compactions stay in the tooltip.

## Why

@Dyqmin: with the window in the label, the popover repeats it, so a click should go straight to the full
breakdown.
