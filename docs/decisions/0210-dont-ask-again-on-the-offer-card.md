---
number: 0210
title: The offer of a nested Session has a "Don't ask again" menu
status: accepted
date: 2026-12-24
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/product/glossary.md, docs/product/roadmap.md, docs/product/visual-design.md]
---
## Decision

Follows ADR 0205.

- The offer card has a **"Don't ask again"** menu: Always start a new Session, Always do it here. A choice answers this card
  and every later offer, in all Sessions. Settings has the same choice, with Ask each time.
- Without a card the call returns at once. The result tells Claude that no card was shown and why, and what to do next: write
  the brief, or do the task here. A new Session then starts with the parent's options and the folder Claude asked for.
- It's read at each offer, so a change counts at once, also in running Sessions.
- **Only offers.** Suggested tasks are Claude's idea and always show their card; `user_asked` always starts.

## Different from the desktop app

- Its menu has a third item, Settings. Ours says in the menu that Settings can change it.

## Alternatives considered

- **Per Workspace or per Session:** more to look for when an offer doesn't show; one choice until someone misses more.
