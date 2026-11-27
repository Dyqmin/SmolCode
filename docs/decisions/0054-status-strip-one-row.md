---
number: 0054
title: The status strip is one row, as tall as the text bar
status: superseded by 0055
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md]
---
## Decision

Narrows ADR 0051's layout. The Status strip's items sit side by side, not one per row: each is "Label value"
(11 pt; label secondary, value primary and medium) over a 52 pt bar. The strip is exactly as tall as a
one-line text bar (26 pt content, 8 pt padding), on its own glass.

## Why

@Dyqmin: the text was "barely visible", and the strip being taller than the text field "isn't a good ux/ui".
