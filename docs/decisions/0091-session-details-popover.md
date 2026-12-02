---
number: 0091
title: Session details are a popover from the header's details line, replacing the Session cards
status: superseded by 0103
date: 2026-12-01
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/product/glossary.md, docs/product/visual-design.md, docs/product/requirements.md]
---
## Decision

Supersedes ADR 0057 (Session cards). Keeps ADR 0058 (the Context reading opens the breakdown) and ADR 0052
(plan limits).

- The header's details line (`DetailsLine`: folder · branch · model · "5% ctx (1M)", and "remote" while
  Remote Control is on) opens **Session details** (`SessionDetailsView`), a popover:
  - Folder (or Worktree) as a path, Branch, Model.
  - Three tiles: **Context · 1M** (click: the breakdown, ADR 0058), **This week** and **5-hour** (click:
    refresh, ADR 0052), colored by `UsageLevel`.
  - **Prompt cache**: Warm · N min left / Expires in Ns / Cold, an estimate (`CacheWarmth`).
  - **Remote Control** (`RemoteControlSection`) when the Session can use it.
- The Session cards, their Settings section and the status item choice (`statusItems`) are removed: every
  reading is always in the popover.

## Why

The cards only showed in windows wider than about 1240 pt and competed with the transcript; the design puts
these facts one click away under the title.

## Consequences

- Usage isn't visible at a glance any more; the details line shows the context share.
- `Esc` in the composer closes Session details (or the Workspace menu) before it can stop a turn.
