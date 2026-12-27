---
number: 0229
title: Connectors are an optional part of a harness's driver; Codex gets its switches with each thread's start and writes its own config
status: accepted
date: 2026-12-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/codex-facts.md, docs/architecture/commands.md, docs/product/glossary.md, docs/product/roadmap.md]
---
## Context

Connectors (ADRs 0130, 0135) ran Claude Code's own code from shared code, so Codex Sessions had none (ADR 0223, "Not yet"). Codex has MCP servers too, but no
flags for them, no tool that needs denying when a sign-in is missing, and a TOML config the app doesn't read.

## Decision

- **`HarnessConnectors` is an optional part of a driver.** The app keeps the switches, tool permissions, statuses and sign-ins, the same for every harness. The
  part reads, applies and changes them, and has the texts and limits that differ (`ConnectorTraits`). It replaces the feature flag for MCP settings.
- **Each harness keeps its own,** by `accountKey(of:)`. Claude Code's stored keys stay as they were.
- **Codex's switches and permissions go with `thread/start`, `thread/resume` and `thread/fork`** as a `config`, never into its file. They're built from a
  `config/read` in the same process just before, as Codex refuses to start with a server it doesn't know. The user's own `disabled_tools` stay in the list.
- **They also hold in a folder that isn't trusted yet,** where the start itself trusts the folder and loads the repo's servers. One that's switched off goes along whole,
  switched off. If one has allowed or blocked tools, the new thread is replaced by another before the first prompt.
- **Looking starts nothing.** Asking Codex for a status starts servers, so that takes a click, or a Session's first start in a folder without a status.
  A helper asks through an ephemeral, read-only thread, which isn't saved and trusts nothing.
- **Codex writes its own config** when the user adds or removes a server, as `claude mcp` does (ADR 0130): through its app-server, against the version just read.
  Running Sessions take the change as they are; one that can't restarts when it's idle.
- **"Default" is the permission that sends nothing.** Codex runs tools that only read without asking, so "Needs approval" would be wrong.

## Consequences

- Only the user's own servers can be added and removed. A repo's and a plugin's can be switched off.
- Nothing is known about a folder until Refresh or its first Session. A status can be old; its age is shown.
- With all Connectors off, a plugin installed later has its servers on until the next status.
- Codex keeps MCP sign-ins where it's set to. In the Keychain they don't belong to one `CODEX_HOME`, so Codex Accounts may share them.
- Not yet: ChatGPT's apps, editing an entry, taking back "Always Allow".

## Alternatives considered

- **`codex mcp add`:** it replaces a server of the same name without asking, can't set headers, may start a sign-in at once, and shows secrets in the process list. Only
  `codex mcp logout` is used, as the app-server has no request for it.
- **Switching servers off in `config.toml`:** that would change every Session, in the terminal too.
- **Reading `config.toml` for a list without a process:** a second reader of Codex's layers and trust rules, for a list without states.
- **Asking for the status after every turn,** as with Claude Code: Codex tries failed servers again each time.
