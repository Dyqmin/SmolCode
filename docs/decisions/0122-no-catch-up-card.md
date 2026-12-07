---
number: 0122
title: No Catch-up card when a Session opens
status: accepted
date: 2026-12-07
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/product/principles.md, docs/product/visual-design.md, docs/architecture/read-model.md, docs/architecture/layouts.md, docs/architecture/overview.md, docs/architecture/how-it-works.md]
---
## Decision

Opening a Session no longer shows the Catch-up card ("Since you last looked"). The `catchUpCard` component,
its view, and the `CatchUp` builder in ReadModel are removed, and the default Layout drops it from the overlay's
`top`. A user Layout that still names `catchUpCard` shows the usual "Unknown component" placeholder.

`lastSeenOffset` is still recorded (the transcript advances it when its end is on screen in the key window);
nothing reads it now.

## Why

- The card floated over the top of the transcript every time a Session with something new opened, and asked to
  be dismissed: it pulled attention instead of protecting it (principle 4). Dominik found it distracting.
- What it summarised is already in front of the user: the transcript opens at the end, the header counts the
  changes, and the Changes sheet lists every file.

## Replaces / alternatives considered

This supersedes ADR 0017.

- **A setting to turn it off**: rejected; nobody asked to keep it, and an off-by-default card is dead weight.
- **A quieter card (smaller, auto-dismissing)**: rejected; any card on open competes with the transcript.
