---
number: 0068
title: Shell mode (`!`) runs commands in the app, with history, re-run and a sticky `cd`; their output goes with the next message
status: proposed
date: 2026-11-29
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/commands.md, docs/architecture/process-lifecycle.md, docs/architecture/read-model.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/product/visual-design.md]
---
**Changed since** (noted 2026-12-28): commands run with `$SHELL -c` and the `PATH` read once from the user's shell; `-l` only when it couldn't be read (ADR 0171).

## Decision

Typing `!` at the start of the composer enters **shell mode** (a `!` chip; Backspace on an empty field
leaves it). Return runs the text as a **Shell command** in the Session's folder:

- **The app runs it, not the CLI:** the user's login shell (`$SHELL -l -c`, so PATH and aliases match
  Terminal), in the Session's folder, stdin `/dev/null`, `PAGER`/`GIT_PAGER`/`MANPAGER=cat`, `TERM=dumb`,
  `NO_COLOR=1`, `GIT_TERMINAL_PROMPT=0`. No approval: the user typed it, as in the TUI. Spawned through the
  `ProcessSupervisor` under its own ID (`shell-<uuid>`), so it carries the Marker, is in the Ledger, is
  reaped after a crash, and Stop ends its whole process group. No `claude` process is started.
- Full-screen and prompting programs (vim, less, man, top, ssh, tmux, sudo, …) aren't run; the card says to
  use Terminal.
- **Output** streams live into a shell card at the end of the transcript (the last 15 lines while running,
  the first 15 with "Show all" afterwards; red with the exit code when it fails). Colors and `\r` redraws
  are stripped.
- **Context:** finished commands wait as pills above the text bar ("goes with your next message", × to
  drop one). The next prompt carries them in front of its text, in the TUI's own tags
  (`<bash-input>`, `<bash-stdout>`, `<bash-stderr>`, plus `<bash-exit-code>` when non-zero), each stream
  clipped to 30,000 characters (start and end kept). Return on an empty field sends just the commands, so
  Claude looks at them. Commands never start a turn by themselves; a still-running one waits for the
  following message.
- **Display:** a prompt's leading shell blocks render as shell cards above its bubble. The TUI's own
  shell lines (`<bash-input>` line, then its output line) become one `.shell` row instead of prompt bubbles.

**Finishing touches** (added 2026-11-29, was ADR 0070; @Dyqmin picked them from a list after trying shell mode):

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
   "finished" sound, if one is chosen (ADR 0067).

**Extended 2026-12-28 (@Dyqmin):** quitting the app stops the commands still running, like every other process it started; a dev server that should outlive it
belongs in Terminal. Stop also holds for a command whose shell isn't there yet: it then never runs.
A command that ends in the folder it began in leaves the sticky folder alone, as another's `cd` may have come in between.

## Why

@Dyqmin asked for the CLI's shell mode. Headless has none (cli-facts.md, "Shell mode"): `!cmd` is a plain
prompt there. Research across agent tools (Codex, Gemini CLI, Amp, Aider, Cursor, Warp) found two models:
output into context automatically, or with the next message. Attaching to the next message costs nothing
until the user asks something, and leaves the user in control of what the model sees.

## Replaces / alternatives considered

- **Like the TUI (run, then Claude replies at once):** a paid turn for every `ls`. Still one Return away
  (send with an empty field).
- **The CLI's internal `bash_command` stdin message:** needs a running `claude`, uses `/bin/sh` (not the
  login shell's PATH), reports output only at the end, the model never sees it, and it's `@internal`.
- **A PTY for interactive programs:** later, if wanted; the terminal Strategy covers full-screen use.
- **Persisting pending commands across restarts:** not done; they're in memory until sent (they're cheap to
  re-run).
- **Background jobs (`cmd &`):** stopped when the command ends, since the supervisor cleans up the finished
  process group. Long-running servers belong in Terminal.
- **A persistent shell process per Session (real `cd`, env, aliases):** a long-lived process for viewing
  would bend principle 1, and its output has no clean command boundaries. Tracking only the directory gets
  the common case.
- **Allowing `cd` anywhere:** commands would quietly run outside the project the Session works on.
- **Deferred:** clickable file paths in output, ANSI colors, Tab completion.
