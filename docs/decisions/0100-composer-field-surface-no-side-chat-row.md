---
number: 0100
title: The composer is an opaque field with a hairline edge; side chats leave the sidebar again
status: accepted
date: 2026-12-01
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/product/glossary.md, docs/architecture/read-model.md]
---
## Decision

Amends ADR 0092 (the composer kept ADR 0033's floating glass) and reverses ADR 0096's sidebar row.

- **Composer:** in ink, an opaque `palette.field` fill (`#2D2B27`) with a 1 pt `palette.fieldEdge`
  (`#3A3733`), `radius.panel` corners, like the design (`fieldSurface`). Its text is the chrome font at
  `type.secondary` (14 pt; monospaced in shell mode). Send and Stop are `controls.composerSend` (38) circles;
  the mic is centered on them. The side chat's field and Revise (`messageFieldSurface`) use the same surface at
  `radius.large`. The system surface style keeps the glass.
- **Side chats** are no longer in the sidebar: the "Side chat" row under the selected Session is removed. They
  open from ⌘;, `/btw` and the transcript's markers, as in ADR 0074. The panel's look from ADR 0096 stays.

## Why

Dominik asked why the composer kept its old glass while the design draws an opaque field, and didn't want
side chats in the left panel.
