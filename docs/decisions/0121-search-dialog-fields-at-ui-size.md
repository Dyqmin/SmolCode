---
number: 0121
title: The search dialogs' fields use the UI text size, not the prose size
status: accepted
date: 2026-12-07
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md]
---
## Decision

Amends ADR 0094 (Session search's field in the chrome font "at prose size") and ADR 0118 (Find in Files' field):
both fields are `type.ui` (13 pt), Session search's in the chrome font, Find in Files' in the chrome mono font,
inside the 44 pt `SearchDialogBar` (ADR 0119).

## Why

Dominik found 15 pt too large in the lower bar.
