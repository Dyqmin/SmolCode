---
number: 0029
title: Terminal Sessions signal "needs you" via an injected PermissionRequest hook
status: superseded by 0164
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/process-lifecycle.md, docs/architecture/cli-facts.md, docs/product/roadmap.md]
---
## Decision

For the terminal Strategy, every spawn passes `--settings <json>` (additive to the user's settings, nothing
written under `~/.claude`) with these hooks. Each hook reports its JSON payload to the app over a local
socket and carries the Marker (`APPNAME_SESSION`, inherited by hook commands):

| Hook | Attention effect |
|---|---|
| `PermissionRequest` | **needs you**, immediately (payload: `tool_name`, `tool_input`, `permission_suggestions`) |
| `Notification` (`notification_type`) | backup "needs you" signal (`permission_prompt` arrives 5–10 s later); other types are logged |
| `PostToolUse` | clears "needs you" once the tool ran (the prompt was answered) |
| `Stop` | turn finished → done, not reviewed |

The approval itself stays in the TUI: the terminal Strategy has no `nativeApprovals` Capability. The
`~/.claude/sessions/<pid>.json` `status` field remains a fallback for running/idle.

This supersedes ADR 0025, which planned `Notification` as the main signal.

## Why

Step 0 spike (CLI 2.1.332, details in [cli-facts](../architecture/cli-facts.md)): with a Write permission
prompt on screen, `PermissionRequest` fired at once, while `Notification` (`permission_prompt`) fired only
after 5–10 s. Hooks injected through `--settings` worked and inherited the Marker.

## Replaces / alternatives considered

- **Notification as the main signal (ADR 0025)**: superseded. It's 5–10 s late.
- **PreToolUse**: fires for every tool call, including ones that need no permission, so it can't tell
  "needs you" apart.
- **Parsing the TUI**: rejected (ADR 0009).
