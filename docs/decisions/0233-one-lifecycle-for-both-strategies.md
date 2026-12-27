---
number: 0233
title: Both Strategies start a Session through one lifecycle, and neither cuts the other's start off
status: accepted
date: 2026-12-27
decided-by: Claude, accepted by @Dyqmin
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

- **A refusal is said, and no prompt is lost:** it goes back to the composer of the Session it was written in, in front of what's typed, and waits there
  if the user is in another Session by then. A refused terminal command isn't put back; the message names it.
- **Closing a terminal that is still starting** waits for it, then stops it, so none runs on unseen.

## Invariants

- A Session has at most one start in progress, across both Strategies.
- A start holds its Session from before the checkout until the process can take work. One that fails lets go of it, and everyone who waited for it hears
  of the failure.
- A Runner that's stopping takes no new work. `isStopping` is true before `shutdown` first waits, and every Runner has to implement it: it has no default.
- `shutdown` may be called several times at once. Each call waits for the process that ran when it was made, and never ends or waits for a later one.
- A Runner whose process has ended can be started again.
- `SessionLifecycle` doesn't know the harnesses: a new one changes nothing in it.
- `SessionLifecycle` decides whether a Session may start, `RunnerPool` whether there's room and which idle process goes.
- The Session lock stays the last word, and the only one against processes that aren't the app's.

`SessionLifecycleTests` runs the table without the app, `ShutdownContractTests` the rules for `shutdown` with every Runner.

## Alternatives considered

- **A headless start waits for the terminal, or closes it:** a prompt would end a TUI the user has just asked for.
- **A state machine that is told of every change:** a second record of what the Runners know, wrong whenever a process ends in a way nobody reported.
- **A registry of Strategies, or rules as data:** there are two, and a new harness doesn't add one. To look at again with another way to run, such as
  remotely.
- **In `RunnerPool`:** it sees a start only after the draft's checkout, where the race was.
