---
number: 0130
title: The native MCP editor changes servers only through `claude mcp`; the app still never writes the CLI's config
status: accepted
date: 2026-12-08
decided-by: "@Dyqmin"
affects: [docs/architecture/commands.md, docs/architecture/runners.md, docs/product/requirements.md, docs/product/roadmap.md]
---
## Decision

`/mcp` (and Edit Servers… in the MCP popover) opens a native **MCP Servers** sheet, the first of the deferred
config editors (ADR 0021). Dominik chose to let it change servers.

- **Reading** stays as it was: `MCPDiscovery` reads `~/.claude.json` and `.mcp.json` (the Account's file;
  ADR 0109) and never writes. Each server shows its name, scope, the command or the URL (with no query or
  user info), and only the **names** of its environment variables or headers, never their values. Plugin servers
  and claude.ai connectors from the last status are listed read-only: "Comes with its plugin" / "Managed on
  claude.ai".
- **Changes go through the CLI**, as one short process per click, in the Session's folder and under its
  Account, spawned through the supervisor:
  - **Add Server…**: a form (name, scope Local / Project / User, type Command / HTTP / SSE, command line or
    URL, `KEY=value` environment or `Name: value` headers) → `claude mcp add-json --scope <s> -- <name> <json>`.
  - **Remove…** (confirmed, saying who else it affects) → `claude mcp remove --scope <s> -- <name>`.
  - **Sign Out** (HTTP and SSE servers) → `claude mcp logout -- <name>`.
  The CLI's error text is shown as it comes. `--` ends the options, so a name can't be read as a flag.
- **Principle 2 holds for the app**: it never edits `~/.claude.json`, `.mcp.json` or anything in a config folder.
  The CLI writes its own files when the user asks for a change, exactly as `claude mcp add` in a terminal would.

## Why

Adding or removing a server can only change the CLI's config, and the CLI knows its own format, scopes and
precedence. Writing the JSON ourselves would duplicate that and risk breaking the file. Going through
`claude mcp` keeps one writer.

## Consequences

- Environment values and headers typed in the form go into Claude Code's config as plain text, as they do with
  `claude mcp add`; the form says so. They pass through the spawned process's arguments (visible to the same
  user's `ps` for an instant), like the inline `--mcp-config` of ADR 0093.
- Changes apply to Sessions that start afterwards, here and in the terminal; a running process keeps what it
  loaded.
- The other config editors (`/hooks`, `/agents`, `/permissions`, `/memory`) stay deferred. When one comes, it
  follows the same rule: the CLI writes if it can, otherwise the editor is read-only.
