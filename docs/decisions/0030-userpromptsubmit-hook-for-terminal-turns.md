---
number: 0030
title: Terminal Sessions also inject a UserPromptSubmit hook
status: superseded by 0164
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/cli-facts.md, README.md]
---
## Decision

In addition to the four hooks of ADR 0029, every terminal spawn injects `UserPromptSubmit` through the same
forwarder. It marks the turn as **working** (`RunnerState.running`) and clears any pending "needs you".
It also tells the Runner that the Session has a JSONL, so a restart uses `--resume`.

ADR 0029 otherwise stands. "Needs you" is still tracked per pending prompt: `PostToolUse` removes the
prompt with the same tool name and input, so a parallel tool that needed no permission doesn't clear it.
`Notification` (`permission_prompt`) counts only when the turn had no `PermissionRequest`.

## Why

- A denied prompt fires no `PostToolUse`, so with only the ADR 0029 hooks "needs you" would stay on until
  the next turn's `Stop`. The user's next prompt is the first reliable signal that the prompt is gone.
- Without it, a terminal Session's turn is "running" only after its first tool call, and the idle timeout
  and the concurrency limit treat a long tool-less turn as idle.
- `UserPromptSubmit` was seen in the step 0 hook spike (it carries the typed `prompt`).

## Replaces / alternatives considered

- **Only the ADR 0029 hooks**: leaves "needs you" stuck after a denial and no start-of-turn signal.
- **`PreToolUse` as a clear signal**: fires for parallel tools while a prompt is still on screen.
- **Treating terminal input (Return) as a new turn**: guesses from keystrokes; close to parsing the TUI
  (ADR 0009).
