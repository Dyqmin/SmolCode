---
number: 0131
title: The MCP popover lists only servers Claude can use; servers needing a sign-in are off and are connected in the MCP Servers sheet
status: accepted
date: 2026-12-09
decided-by: "@Dyqmin"
affects: [docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/product/review-notes.md]
---
## Decision

ADR 0129 stays as it was, except where its servers show and where sign-in happens. Dominik's call: "keep this
part simple".

- **The popover lists only servers Claude can use**: config servers (status unknown or fine), and plugin servers
  and claude.ai connectors that the last status shows connected or connecting. Servers that **need a sign-in or
  failed aren't listed**. A footnote counts them and points to Edit Servers…. Rows use the names people know
  ("Asana" with "Design plugin" under it, "Slack" with "claude.ai connector"), not `plugin:design:asana`. There's
  no Sign In button in the popover any more.
- **Those servers are off in every Session**: when the last status of the folder says a server needs a sign-in or
  failed, its tools are denied at spawn (`--disallowedTools=mcp__<server>`), on top of the Session's own choice
  (`all` and `excluding`; `none` and the older `only` already load nothing else). A server in that state offers
  only an `authenticate` / `complete_authentication` stub (cli-facts), which a headless Session can't finish:
  the model only answers "this session is non-interactive".
- **The status is read without spawning** after each turn (at most once a minute), from the Session's running
  process, so the next spawn knows. Check and the helper process stay as in ADR 0129.
- **The MCP Servers sheet** (ADR 0130) is laid out like the desktop app's connectors page: **Active** and
  **Not active**, readable names, the kind (Local / Project / User server, claude.ai connector, `<Plugin>` plugin)
  and the host or command under each. **Connect** (ADR 0129's sign-in) is on Not active rows that can sign in;
  a failed server shows its error there. Check Status sits on the Active header.

## Why

A server that waits for a sign-in does nothing in a Session except tempt the model into a sign-in it can't do.
The popover is a per-Session switchboard; connecting accounts is a settings task, done once.

## Consequences

- A server connected elsewhere (claude.ai, the desktop app) stays off in Sessions until the app sees a newer
  status: after the next turn of a running Session, or Check. A process that's already running keeps its flags
  until it restarts (idle timeout, or a switch change).
- After a relaunch the status is unknown until a process answers, so no server is switched off for that reason on
  the first spawn.
