---
number: 0199
title: The environment card is off by default, toggles from the Session's bar, and sits in the center of a new Session
status: accepted
date: 2026-12-23
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/architecture/read-model.md, docs/architecture/workspaces.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

Supersedes ADR 0158 (the card's own corner button); amends ADRs 0103 and 0185.

- **The Session's bar has the card's button** (`laptopcomputer`), left of Terminal; ⌘I and the View menu do the same. The
  card has no button of its own, and hidden it draws nothing: the small circle of ADR 0158 is gone.
- **Off by default,** at every launch. Turned on, it stays on for every Session until it's turned off.
- **A new Session always shows the card,** in the center of its screen under "What are we working on?", whatever the
  button says. It holds the folder and branch pickers (ADR 0185) as rows, and Connectors. The button is disabled there,
  and in the Claude terminal, which has no card.

## Why

Over a transcript the card takes room from the reading column for facts that are rarely needed. Before the first prompt
there's no content to cover, and where the Session will run is what there is to decide.
