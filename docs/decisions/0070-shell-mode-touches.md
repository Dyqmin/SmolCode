---
number: 0070
title: "Shell mode touches: history, re-run, timing, a monospaced field, Ask Claude, sticky cd, a sound for long commands"
status: proposed
date: 2026-11-29
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/commands.md, docs/product/visual-design.md]
---
## Decision

Extends ADR 0068:

1. **History:** in shell mode, ↑ on an empty field (or while browsing) steps back through earlier `!`
   commands, ↓ forward to an empty field. Last 200, newest last, in the app's defaults (`shellHistory`).
2. **Re-run (↻):** a finished pending card runs again and takes the old card's place; a sent card in the
   transcript runs its command again as a new pending one.
3. **Timing:** a running card ticks its elapsed time; a finished one shows how long it took ("0.3s",
   "14s", "3m 05s"; with the exit code when it failed).
4. **Monospaced field** while in shell mode.
5. **Ask Claude:** a failed pending card has "Ask Claude why it failed", which sends "This failed. Why?"
   with the attached commands.
6. **`cd` sticks:** after each command the shell writes the directory it ended in to a temp file
   (POSIX shells and fish; other shells don't carry over). The next command starts there, if it is inside
   the Session's folder; otherwise it starts in the folder again and the card says so. The placeholder
   names where the next command runs (`SmolCode/packages/web`). The model sees a command that ran in a
   subfolder as `cd <dir> && <command>`.
7. **Sound:** a command that ran 10 s or longer and ends while the app isn't in front plays the
   "finished" sound, if one is chosen (ADR 0069).

## Why

@Dyqmin picked these from a list of finishing touches after trying shell mode.

## Replaces / alternatives considered

- **A persistent shell process per Session (real `cd`, env, aliases):** a long-lived process for viewing
  would bend principle 1, and its output has no clean command boundaries. Tracking only the directory gets
  the common case.
- **Allowing `cd` anywhere:** commands would quietly run outside the project the Session works on.
- **Deferred:** clickable file paths in output, ANSI colors, Tab completion.
