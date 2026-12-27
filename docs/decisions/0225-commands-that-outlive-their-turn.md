---
number: 0225
title: Commands that outlive their turn are listed under the composer, keep their Session's process alive, and the agent hears how they ended
status: accepted
date: 2026-12-26
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/process-lifecycle.md, docs/architecture/codex-facts.md, docs/product/glossary.md, docs/product/roadmap.md]
---
## Context

A shell command the agent started can run on after its turn: a server, a watcher, a long build. With Codex its output and its end still arrive, but its
transcript has nothing of it until it's over, and the model isn't told when that is. The app forgot such commands at the turn's end, so nothing showed them or
could stop them, and the idle timeout ended them unseen.

Codex tells the agent only the number of a command that ended after its turn, not which it was or how it ended, and nothing of one the user stopped. A
goal (ADR 0226) goes on turn after turn without a user's message, for hours, and so went on as if its server or build still ran.

## Decision

- **One pill under the field, "2 running",** only while there are any. Its popover lists each command with its time, its last lines and Stop, and Stop All for
  several. A command goes from the list when the harness says it's over, not when Stop is clicked; then its step is in the transcript.
- **The composer's Stop ends what its own turn started.** What an earlier turn left running has its own Stop.
- **A Session with such commands counts as busy:** no idle timeout, no eviction (as with Remote Control, ADR 0064), and it isn't offered to be stopped when a
  Workspace is left. It uses a slot of the limit (ADR 0011). Attention stays "idle": the agent does nothing, and nothing needs the user.
- **The agent hears how they ended, with the user's next message,** hidden in front of it: by itself with its exit code, stopped by the user, or with its process
  (a rewind, quitting). It never starts a turn. While a goal runs it hears at once (below). The notes outlive a restart of the app.
- **It belongs to no harness:** a Runner reports `RunningCommand`s. Claude Code's reports none; its background tasks aren't followed.

**While a goal runs** (added 2026-12-27, was ADR 0230):

- **The note joins its running turn,** hidden, as soon as the command ends. Reports of nested Sessions already reach a goal that way.
- **It never starts a turn.** Between two of the goal's turns, and for commands that ended before the goal started, the note waits for the next turn's start. If the
  goal is over by then, it goes with the user's next message, as before. `ChatRunner.tellRunningTurn` answers whether a turn took it.
- **It doesn't count as work:** three turns in a row without a tool call still pause the goal.

## Alternatives considered

- **A card at the transcript's end,** like the user's own `!` commands: unseen when scrolled up, between the reply and the composer in the next turn, and for a server it
  would stay for hours. `!` commands are short, and go with the next message.
- **A time limit:** it would end servers.
- **Asking before quitting:** ending with the app is what one expects of them.
- **Telling a goal in its objective:** the user reads and edits that, and it would be set again with each command.
- **Telling a goal by an ordinary message:** when the goal has just ended, that starts a turn nobody asked for.
