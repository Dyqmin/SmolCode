---
number: 0156
title: New Sessions start with the model, effort and mode picked last in any Session; each Session keeps its mode across restarts
status: accepted
date: 2026-12-14
decided-by: "@Dyqmin"
affects: [docs/architecture/workspaces.md]
---
## Decision

Amends ADR 0060 (the last model picked for a *new* Session was the next default) and ADR 0103 (effort kept per
Session; the mode kept in memory only).

- **Defaults for new Sessions.** The model, effort and mode picked last, under any Session's composer (or with
  `/model`), are what a new Session starts with: its draft shows them and its first start passes `--model`,
  `--effort` and `--permission-mode`. Kept in the app's defaults (`newSessionModel`, `newSessionEffort`,
  `newSessionMode`). Plan isn't kept as a default: it's picked for a task (ADR 0072).
- **Per Session.** The mode picked for a Session is kept across restarts in the app's defaults
  (`sessionModes`), like its model and effort, and passed as `--permission-mode` when it starts again.

Nothing is written to `~/.claude` (principle 2): the CLI's own `defaultMode` and model settings are left alone.

## Why

@Dyqmin: "i always have to select model effort and mode. it isn't preselected. it should be saved". A model
picked in a running Session didn't become the next default, effort and mode had no default at all, and the mode
was lost on restart.

## Limits

- A Session with no choice of its own still shows the mode and effort its last reply recorded but starts
  without the flags, so the CLI uses its own defaults; unchanged by this decision.
