---
number: 0231
title: A Codex Session run elsewhere works while its turn is open and a process has its thread
status: accepted
date: 2026-12-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/codex-facts.md]
---
## Context

Codex has no list of running Sessions like Claude Code's. One run in a terminal or another app counted as working while its file grew, plus 10 s. A long quiet command, like a
build, read as done and landed in "finished", and a command that outlived its turn read as 10 s of work.

## Decision

- **A Session is working when its latest turn has started and not ended, and a live process has the thread.** Codex writes both ends of a turn to the file, and the process
  that has a thread keeps its lock file open.
- **A turn older than the thread's lock file is dead.** After a crash a turn never gets its end, but whoever opens the thread next makes a new lock file.
- **Only events, nothing repeating** (ADR 0173): the file's writes, the lock folder, and the exit of the process that has the thread. Who that is takes about 125 ms to find, so
  it's asked in the background, once per lock file, and only when a turn is open.
- **An end counts 1 s later,** once per end: a goal's next turn starts right after the last one's.
- **The harness's driver reports its working Sessions,** and their writes mean nothing then. Claude Code's driver reports none: its registry and the 10 s after a write stay.

## Alternatives considered

- **A longer wait after a write:** a build can be quiet for longer than any wait, and a finished Session would look busy for as long.
- **Comparing the turn's start with the process's:** wrong when a long-lived process, like Codex's app-server daemon, reopens a crashed thread.
- **`thread_settings_applied` as the sign of a reopened thread:** ordinary turns write it too.
- **Trying the lock itself:** holding it for a moment could make Codex refuse the thread.

## Consequences

- A Session that waits for an approval shows as working: the file doesn't record approvals.
- A Codex without lock files never shows as working elsewhere. There is no fallback.
