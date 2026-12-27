---
number: 0233
title: Both Strategies start a Session through one lifecycle, and neither cuts the other's start off
status: proposed
date: 2026-12-27
decided-by: Claude
affects: [docs/architecture/runners.md, docs/architecture/process-lifecycle.md, docs/architecture/overview.md]
---
## Context

ADR 0232 made headless starts one per Session, and left the terminal beside them. `TerminalCoordinator.open` looked once whether a headless start
was under way, then waited for git and the shell's `PATH`, so one could begin in between. The two then competed for the Session lock, or the terminal
stopped a process that a prompt was on its way to. A headless start didn't look at the terminal at all: it failed on the lock, and by then had taken
the terminal's place in `RunnerPool`, which no longer stopped it on quit. A prompt sent while an idle process was being stopped went to that process.

## Decision

- **One phase per Session,** in `SessionLifecycle`: stopped, starting, running or stopping, the last three with the Strategy. `RuntimeCoordinator` and
  `TerminalCoordinator` both start through it; what a start does stays theirs.
- **Only the starts are kept.** Running and stopping are read from the Runners (`currentState`, `SessionRunner.isStopping`): a process can end by itself,
  and the pool stops idle ones.
- **The same rules for both:**

  | Phase | Headless start | Terminal start |
  |---|---|---|
  | starting, same Strategy | gets the same one | gets the same one; with a command to run: refused |
  | starting, the other | refused | refused |
  | running headless | that process | stops it, between turns only |
  | running in the terminal | refused | that terminal |
  | stopping | waits, then starts | waits, then starts |

- **A refusal is said, and nothing is lost:** a prompt goes back to the composer.
- **Closing a terminal that is still starting** waits for it, then stops it, so none runs on unseen.

## Alternatives considered

- **A headless start waits for the terminal, or closes it:** a prompt would end a TUI the user has just asked for.
- **A state machine that is told of every change:** a second record of what the Runners know, wrong whenever a process ends in a way nobody reported.
- **In `RunnerPool`:** it sees a start only after the draft's checkout, where the race was.
