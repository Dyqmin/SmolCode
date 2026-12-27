---
number: 0094
title: Session search takes the design's results-and-preview panel; ⇥ cycles its scopes
status: accepted
date: 2026-12-01
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/workspaces.md, docs/product/visual-design.md]
---
**Changed since** (noted 2026-12-28): the field is 13 pt, in the 44 pt bar both search dialogs share (ADR 0118).

## Decision

Part of the redesign after the "Claude Code UI — minimal" design. Amends ADR 0046's look; what it searches and
how opening works (ADR 0046) don't change.

- The header is the search field (chrome font at prose size) with the scope as a chrome button: the
  Workspace's name, "All Workspaces" or "Unsorted (N)". **⇥** (or a click) cycles This Workspace → All
  Workspaces → Unsorted. The segmented control is gone.
- Result rows: the Session's Attention dot, its name, the Workspace · Section (in All) or the time on the
  trailing edge; under it the matched prompt (two lines) with the query's words marked, else folder · branch.
  The highlighted row has a neutral wash (radius 14).
- The preview: the name with its status pill, a monospaced line of where it lives, and Open ↵ (or the import
  button) on the trailing side; the transcript's last rows; a footer with the last activity and the keys.
- Not done: matching reply text and opening at the match ("Match 1 of 2", "open at match"). Search still
  matches names, folders, branches, Sections and prompts; replies would need their own index.

## Why

Dominik chose the design and its ⇥ scope key. Keeping Unsorted as a third scope keeps importing (ADR 0046),
which the design doesn't show.
