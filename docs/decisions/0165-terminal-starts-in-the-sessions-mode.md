---
number: 0165
title: The terminal starts in the Session's mode and gets the bypass option only in Bypass
status: accepted
date: 2026-12-16
decided-by: "@Dyqmin"
affects: [docs/architecture/runners.md, docs/architecture/cli-facts.md]
---
## Decision

Amends ADR 0103's "every spawn gets `--allow-dangerously-skip-permissions`" for the terminal Strategy.

- An embedded terminal starts in **the mode the mode menu shows** for the Session (`currentMode`: the running
  process's, else the one wanted for the next start, else the one picked last, else the JSONL's), passed as
  `--permission-mode` (Plan included). With no known mode, nothing is passed and the CLI's default applies.
- It gets `--allow-dangerously-skip-permissions` **only when that mode is Bypass**.
- Headless spawns are unchanged: the option on every spawn, so Bypass can be switched to over the control
  channel.

## Why

- The interactive TUI shows a full-screen "Bypass Permissions mode" warning (No, exit / Yes, I accept)
  whenever `--allow-dangerously-skip-permissions` is passed, even with `--permission-mode manual`
  (cli-facts.md, "Effort, mode and model under the field"). Dominik hit it opening a Manual Session in the
  terminal: a warning for a mode nobody picked.
- The terminal has no control channel: its mode is switched inside the TUI (⇧⇥), not from the app's menu, so
  the option buys nothing there unless the Session is already in Bypass.
- Starting in the shown mode means the terminal behaves as the Session looked a moment ago in the composer.

## Replaces / alternatives considered

- **The option on every spawn (ADR 0103) for the terminal too**: shows the warning on every terminal start.
- **No mode at all for the terminal**: the TUI would start in the user's default mode, not the Session's.
