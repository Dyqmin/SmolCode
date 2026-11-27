---
number: 0052
title: Plan limits are one global reading, updated by every turn and refreshed by a click
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md, docs/architecture/cli-facts.md]
---
## Decision

Extends ADR 0051. The plan's limits are one account-wide reading (`AppModel.planLimits`, kept across
launches). The newest reading wins, whichever way it came:

- a `rate_limit_event` from any Session's headless turn;
- the text of a `/usage` the user ran in a Session;
- a click on the **5h** or **Week** row, which runs a one-off `claude -p /usage --no-session-persistence`
  (`UsageCheck`) through the supervisor (Marker, Ledger). The CLI answers it locally: no API call, cost 0,
  no Session saved. The row shows "…" while it runs.

`/usage`'s "Current session" line is the five-hour window and "Current week (all models)" the weekly one;
an unreadable reset time keeps the percentage.

## Why

@Dyqmin: "keep usage as global state. each session updates it. on top of it you can go with option A"
(refresh on request). A click is the user asking, so principle 1 (viewing spawns nothing) holds.

## Limits

- The CLI makes an empty project folder under `~/.claude/projects` for the check's folder even with
  `--no-session-persistence` (cli-facts). The check always runs in one folder of the app's
  (`<support>/UsageCheck`), so that's one folder, reused.
- `/usage` sends no `rate_limit_event`; its text is undocumented and parsed leniently.

## Alternatives

- **Refresh on a timer** (option B): not now; it would spawn processes while only viewing.
