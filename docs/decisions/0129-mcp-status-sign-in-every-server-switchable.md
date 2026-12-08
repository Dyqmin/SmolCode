---
number: 0129
title: MCP status and sign-in over the control channel; every server switchable per Session by deny rules
status: superseded by 0131
date: 2026-12-08
decided-by: Claude, accepted by "@Dyqmin"
affects: [docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/architecture/process-lifecycle.md, docs/product/requirements.md, docs/product/roadmap.md, docs/product/review-notes.md]
---
## Decision

This extends ADR 0093's MCP popover with what it left out: each server's status, signing in, and plugin servers
and claude.ai connectors. Dominik chose the scope and the Check button.

- **Status comes from `mcp_status`** (cli-facts, "MCP status, sign-in and switches headless"), asked of the
  Session's running headless process when the popover opens. That spawns nothing. The reply lists plugin servers
  and claude.ai connectors too, so the popover shows three groups: Configured (config files, as before),
  Plugins, and claude.ai connectors. Each row has a static dot: connected green, needs sign-in amber, failed red,
  connecting gray, unknown hollow. Its caption shows the tool count or the error. The last status is kept per
  folder and Account, in memory only, with its age shown ("Status from 3 min ago").
- **Check** (Dominik's choice): when no Session process runs, a click starts a **helper process**. It is a
  `claude -p` in stream-json, in the Session's folder and under its Account, run with `--no-session-persistence`.
  It never gets a prompt, so there's no model call. It asks `mcp_status` until no server is `pending` (at most
  12 s), then stops. It is spawned through the supervisor like `UsageCheck` (Marker, Ledger, process group) and
  never runs because something was viewed (principle 1, ADR 0003; the same click rule as ADR 0052).
- **Sign In** on a row that needs one sends the hidden `mcp_authenticate` (to the running process, else to a
  helper) and opens the answer's `authUrl` in the browser:
  - OAuth servers (`callbackExpected: true`): the CLI takes the browser's callback on its own localhost port.
    The app asks for the status every 2 s, for up to 5 minutes, until the server connects, then stops the helper.
  - claude.ai connectors (`callbackExpected: false`): the sign-in ends on claude.ai, so the row shows **Done**.
    Done sends `mcp_reconnect` and reads the status again.
  - Servers whose auth server takes no new clients (`CLIENT_REGISTRATION_UNAVAILABLE`) get no button. The caption
    says why.
  The CLI stores the credentials (or claude.ai keeps them), so the next spawn of any Session has them.
- **Every server can be switched off per Session**, with a **deny rule**: `--disallowedTools=mcp__<server>,…`
  as a single argument (the `=` form, so it can't swallow a positional prompt). The server still connects, but
  Claude can't use its tools. This works for plugin servers and claude.ai connectors, which `--mcp-config`
  can't carry (ADR 0093, cli-facts), and writes nothing. The new choice is `MCPSelection.excluding([names])`:
  all on is `all` (no flags), all off stays `none` (`--strict-mcp-config` with no servers, so nothing loads).
  Choices stored as `only([names])` keep their old behavior until a switch is flipped.
- **`mcp_toggle` is never used**: it persists to `~/.claude.json` (`disabledMcpServers`, probed), so it isn't
  per-Session and would break principle 2.

## Why

The model told Dominik "this session is non-interactive, so I can't run that flow" for a server that needed
OAuth. Until now the only way out was the TUI's `/mcp` in the terminal. The control channel can do the sign-in;
it needs a running process for that and for the status, and a click is the honest moment to start one. Deny
rules are the only per-Session switch that reaches plugin and claude.ai servers without writing the user's
config.

## Consequences

- A server switched off still starts (stdio) or connects (HTTP) in that Session's process. It costs a little
  memory, and its status still shows. `none` keeps loading nothing.
- ❔ Not verified: deny rules in Bypass mode (the probe was blocked). The CLI documents deny rules as winning over
  every mode; a check is on Dominik's list (review-notes).
- `mcp_authenticate` is hidden and can change without notice (risk accepted as in ADR 0045). A failure shows on
  the row with the CLI's words.
- Status isn't persisted: after a relaunch the popover shows "not checked" until a process answers.
