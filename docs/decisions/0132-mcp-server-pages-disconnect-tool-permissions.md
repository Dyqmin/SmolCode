---
number: 0132
title: MCP server pages with Disconnect and per-tool permissions, kept by the app and passed as flags
status: accepted
date: 2026-12-09
decided-by: "@Dyqmin"
affects: [docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/product/review-notes.md]
---
## Decision

Dominik asked for the desktop app's flow in the MCP Servers sheet (ADRs 0130, 0131): a ⋯ menu per server, a
Disconnect, and a page per server with its tools and their permissions.

- **⋯ menu** on every row and on the server's page: **Refresh Tools List** (`mcp_reconnect`, then the status),
  **Disconnect** (connected OAuth servers), **Details**, and **Remove…** for config servers.
- **Disconnect**:
  - a claude.ai connector opens claude.ai's connector settings in the browser, and the sheet says to choose
    Disconnect there, then Check Again. The CLI can't do it locally: `mcp_clear_auth` refuses `claudeai-proxy`
    (probed), and the TUI's own `/mcp` sends people to claude.ai too. The desktop app does it with the claude.ai
    web sign-in, which this app doesn't have.
  - any other HTTP or SSE server runs `claude mcp logout <name>` (ADR 0130's Sign Out, renamed).
  First-party connectors on `api.anthropic.com` (Claude Data, Claude Docs, Meetings) get no Disconnect.
- **The server's page**: the address (URL without query or user info, copyable; for a claude.ai connector the
  connector's own URL, for example `mcp.atlassian.com/v1/mcp`), status, where it comes from, the names of its
  environment variables or headers. Then its tools from `mcp_status`, in two groups like the desktop app:
  **Interactive tools** and **Read-only tools** (the server's `annotations.readOnly`). Each tool and each group
  has a menu: **Needs approval** (default), **Always allow**, **Blocked**.
- **Tool permissions are the app's own data** (defaults `mcpToolPolicies`, per Account, server and tool), never
  written to Claude Code's settings. At every spawn: Always allow → `--allowedTools=mcp__<server>__<tool>,…`,
  Blocked → added to the one `--disallowedTools=` argument (deny wins). Needs approval adds nothing, so Claude
  Code's own settings and the Session's mode decide. A change restarts the Session's idle process; other
  Sessions pick it up when they next start.

## Why

Same flow as the desktop app, without a second writer of Claude Code's settings (principle 2, ADR 0130):
per-spawn flags are the CLI's own mechanism for a host's choices, like the desktop app's per-tool policies.

## Consequences

- The choices apply to Sessions this app starts (headless and terminal), not to `claude` run elsewhere.
- ❔ `--allowedTools` for an MCP tool wasn't checked with a real tool call (that needs a model call); the CLI
  documents it. Deny was checked (ADR 0129).
- A tool list is only known while the server is connected; a server that isn't shows "Its tools show once it's
  connected".
- claude.ai lists every connector of the account, including ones never connected (`neverConnected`), for example
  "Atlassian MCP" (`mcp.atlassian.com/v2/mcp`) beside the connected "Atlassian" (`…/v1/mcp`). They show under Not
  active with their address; the desktop app seems to hide some of them, by a rule we don't know.
