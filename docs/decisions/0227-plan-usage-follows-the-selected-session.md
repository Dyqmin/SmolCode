---
number: 0227
title: Plan usage shows the plan of the selected Session, and a goal warns near its limit
status: accepted
date: 2026-12-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/workspaces.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Context

The card showed the current Workspace's Account (ADR 0109). With Codex there are two plans in one Workspace, and a Session can run under another Account
than its Workspace's. A goal without a limit (ADR 0226) ends at the plan's, so that number matters most while one runs.

## Decision

- **The card shows the plan the selected Session runs on:** its harness and its Account. Without a Session, the one a new Session would use. The hover
  card says whose it is.
- **Readings are kept per harness and Account.** Codex says which login they belong to; another login's replace them.
- **From 85% a running goal's pill names the limit** ("5h 87%"), and its popover says when it resets. Nothing pauses before the limit. A goal that reached it
  says when the plan can be used again.
- Codex's session files aren't read for this: they don't say whose numbers they have.

## Alternatives considered

- **Both plans at once:** four lines, against ADR 0207, and one of them is never about what's on screen.
- **Pausing a goal at a share of the plan:** a guess, like the time limit ADR 0226 dropped. It can be added as a choice.
