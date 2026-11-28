---
number: 0068
title: Shell mode (`!`) runs commands in the app; their output goes with the next message
status: proposed
date: 2026-11-29
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/commands.md, docs/architecture/process-lifecycle.md, docs/architecture/read-model.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/product/visual-design.md]
---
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
