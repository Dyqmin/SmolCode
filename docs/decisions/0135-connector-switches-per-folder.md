---
number: 0135
title: Connector switches are per folder, shared by every Session in it; no per-Session choice and no folder default
status: accepted
date: 2026-12-09
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/architecture/runners.md, docs/product/review-notes.md]
---
## Decision

Dominik: "keep the state across all Sessions in a folder the same"; in practice nobody switches a server off for one
Session only, and per-Session choices plus a folder default for new Sessions (ADR 0133) were complexity without
value.

- **One switch state per folder and Account** (app defaults `mcpFolderSelections`: `mcpKey` → `MCPSelection`;
  absent = all on). Every Session in the folder runs with it, new ones included. A server added later is on
  (the choice is stored as `excluding` the ones off).
- Switching in any Session's card changes the folder's state: idle headless processes of the folder's Sessions are
  stopped so their next turn starts with it; busy ones and open terminals pick it up on their next start. The
  footnote says "Switches apply to every Session in `<folder>`".
- **Gone:** "Use for new Sessions in `<folder>`", the folder default and the freezing of older Sessions' choices
  (ADR 0133). The per-Session choices stored before (`session_mcp`, migration `v4-session-mcp`) are no longer read;
  every folder starts all on. The table stays (no migration that drops user data).
- Unchanged: the card's Connectors row as the one place (ADR 0134), the saved and shared status (ADR 0133), tool
  permissions per Account (ADR 0132), servers needing a sign-in off everywhere (ADR 0131).

## Why

One rule people can predict without reading anything: a folder's Connectors are the folder's.

## Consequences

- A Session that had its own switches (ADR 0093 onwards) now follows its folder; set them again in the card if
  needed.
- Two Sessions in one folder can't run with different Connectors (use `/mcp`'s config, or another folder, if ever
  needed).
