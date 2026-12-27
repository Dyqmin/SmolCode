---
number: 0228
title: An Account belongs to one harness, and a Workspace picks one for each
status: proposed
date: 2026-12-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md, docs/architecture/workspaces.md, docs/architecture/read-model.md, docs/architecture/process-lifecycle.md, docs/architecture/codex-facts.md]
---
## Context

ADR 0109 made an Account a Claude Code config folder, one per Workspace. Codex keeps a login the same way, in the folder `CODEX_HOME` names, with its config and threads.
Every Codex Session counted as the Default Account's, Claude Code's.

## Decision

Extends ADR 0109; what it says of `CLAUDE_CONFIG_DIR` stays.

- **An Account is a name, a harness and that harness's folder.** Each harness has its own Default Account: `~/.claude`, `~/.codex`.
- **A Workspace picks one per harness,** for new Sessions. It starts on the default ones. A Session's Account is still the folder its file is in.
- **Codex signs in on its page in the browser,** started from the app, as Codex tells the app how it ended. The app reads no login and writes nothing in the folder.
- A new Codex folder starts empty: its own settings, MCP servers and Sessions. The form says so.

## Alternatives considered

- **One Account with a folder for each harness:** a "Work" Account without its Codex folder would have to use the private login, the accident ADR 0109 is there to prevent.
- **Codex's own switching between accounts:** off in 0.180.0, and it changes the login of the whole folder, not of a Workspace.
- **Signing in through Terminal,** as for Claude Code: the app couldn't see it end.
