---
number: 0025
title: Needs-you signal for terminal-strategy Sessions
status: superseded by 0029
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/process-lifecycle.md, docs/architecture/cli-facts.md]
---
## Decision

Inject hooks per spawn via `--settings <json>` (additive to the user's settings): `Notification`
and `Stop` hooks, plus `PreToolUse` if needed. The hook command reports to the app over a local socket and
carries `APPNAME_SESSION`, so the event maps to a Session and Runner. This sets the "needs you" and
"done" Attention states for the terminal Strategy. Nothing is written under `~/.claude`.

Fallback signal: the `status` field in `~/.claude/sessions/<pid>.json`. Observed values: `idle`, `busy`.
Other values (`waiting`, `needs_input`, `blocked`) appear in the CLI binary but are unverified in that file.

## Why

We never parse terminal output (ADR 0007), and the JSONL doesn't show a pending approval until it is
resolved, so the Read model alone can't produce "needs you" for terminal Sessions.

## Replaces / alternatives considered

- **Parsing the TUI**: rejected, ADR 0009 reasoning.
- **Writing hooks into the user's settings files**: rejected; never write under `~/.claude`, and it would
  affect Sessions not run by the app.
- **Polling the sessions registry only**: insufficient alone until its status values are verified.
