---
number: 0027
title: Headless is the main Strategy; the native composer is the main input
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/runners.md, docs/architecture/commands.md, docs/architecture/overview.md, docs/product/vision.md, docs/product/requirements.md, docs/product/roadmap.md]
---
## Decision

- **The native composer (a real Mac text field) is the main input for every Session.**
- **Headless (`claude -p` with stream-json) is the default Strategy** behind it, and it moves into
  **Milestone 1**. It provides streaming text, native approvals (inline cards) and a reliable running/idle
  state.
- **The embedded terminal is the second Strategy.** It stays in Milestone 1 as the backup: built-in commands
  that only work in the TUI (`terminalFallback`), and an escape hatch when something misbehaves. "Open in
  terminal" switches Strategy between turns.
- **No hidden PTY.** ADR 0009 stands: the composer never types into a terminal the user can't see.
- **Billing safeguards stay:** each Session shows which billing path its turns ran on (`entrypoint`: `sdk-cli`
  vs `cli`), and one setting can make the terminal the default for all Sessions if Anthropic changes how `-p`
  is billed.
- **Step 0 checks** (before building on headless): compare comparable turns on the usage page; check how `-p`
  handles AskUserQuestion and plan mode; check the approval path (`--permission-prompt-tool`, falling back to
  a PreToolUse hook); check that one process with stdin kept open serves several turns.

This supersedes ADR 0023 (terminal default, headless opt-in). It amends ADR 0007 (the terminal is no longer
the default Strategy) and ADR 0008 (headless moves from Milestone 2 to Milestone 1). The rest of those ADRs
stands.

## Why

- @Dyqmin wants the native text box to be the main input, with Mac text editing (spell check, dictation,
  Writing Tools) and the Picker and Chip, and the terminal as a second option.
- Headless is the only reliable way to put a native input in front of `claude`. The alternative, typing
  into a hidden terminal, can't see what the TUI is showing (a permission prompt, a menu, a running turn) and
  was rejected in ADR 0009.
- Billing: the official support article "Use the Claude Agent SDK with your Claude plan" says `claude -p`
  "still draw[s] from your subscription limits"; the announced separate pool was paused (details in ADR
  0023). The safeguards above cover a future change.

## Replaces / alternatives considered

- **Terminal as the default, headless opt-in (ADR 0023)**: superseded. It left no native main input.
- **Terminal as the only Strategy, with a native draft field pasting into it**: rejected. It's fragile in the
  same way as a hidden PTY.
- **Hidden PTY behind the composer**: rejected again, see ADR 0009.
