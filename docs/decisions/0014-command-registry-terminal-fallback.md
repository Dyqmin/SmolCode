---
number: 0014
title: Command registry with terminal fallback; skills and custom commands first
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/commands.md, docs/product/requirements.md, docs/architecture/cli-facts.md]
---
## Decision

- Every command is a registry entry (module CommandSystem) with a source (built-in, custom, skill, plugin,
  app, later mod) and a handler: `.prompt`, `.intent`, `.nativeView` or `.terminalFallback`.
- Day one: discover custom commands and skills by scanning user (`~/.claude/commands`, `~/.claude/skills`),
  project (`.claude/commands`, `.claude/skills`) and installed plugin folders, parsing front matter
  (`description`, `argument-hint`, `user-invocable`, `disable-model-invocation`). Commands without front
  matter take their description from the first body line. Pure file reading, no process.
- Every built-in CLI command starts as `terminalFallback`, run only when the Session is idle, and is ported
  to a native handler one at a time. The built-in list is not hard-coded tightly; unknown `/x` in headless
  mode goes to the fallback.
- The porting list lives in `docs/product/requirements.md`.

Verified: `-p` expands custom commands and skills sent as message text; the stream init event exposes
`slash_commands` and `terminal_slash_commands` (see [cli-facts](../architecture/cli-facts.md)).

## Why

Gives full CLI coverage on day one while allowing native handlers incrementally.

## Replaces / alternatives considered

- **Native-only commands**: rejected; huge surface, always behind the CLI.
- **Asking the CLI for the command list at runtime**: needs a process; violates ADR 0003 for discovery.
