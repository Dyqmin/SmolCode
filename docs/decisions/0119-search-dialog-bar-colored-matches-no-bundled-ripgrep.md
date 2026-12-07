---
number: 0119
title: Search dialogs get a lower bar, Find in Files rows are syntax-coloured, and ripgrep is never bundled
status: accepted
date: 2026-12-07
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/product/review-notes.md, docs/architecture/files.md]
---
## Decision

Amends ADR 0118 (Find in Files) and ADR 0094's look (Session search), after Dominik tried them.

- **One bar for both search dialogs**, `SearchDialogBar` (Components): the magnifier, the field and its trailing
  controls, `controls.bar + spacing.m` tall (44 pt; was 64).
- **Find in Files rows are syntax-coloured**: each visible row's line is highlighted on its own, off the main
  thread, when the row appears (only visible rows exist). A matched run takes the text colour on its wash, in
  the rows and in the preview, since a syntax colour on the wash can be unreadable (a string's red on yellow).
- **ripgrep is never bundled**: SmolCode uses the `rg` it finds. ADR 0118 left bundling open; it's closed.

## Why

- Dominik found the bars too tall in both dialogs, and the plain rows flat next to the coloured preview.
- Sessions may later run over SSH: search would then run `rg` on the remote machine, where an app-bundled binary
  wouldn't be (decided by @Dyqmin).

## Replaces / alternatives considered

- **Colouring a row from its whole file's highlight** (exact inside multi-line strings and comments): reading
  and highlighting every matched file to colour one line each is far more work; a line on its own is right
  almost always.
