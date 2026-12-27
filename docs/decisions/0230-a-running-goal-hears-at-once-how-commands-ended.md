---
number: 0230
title: A running goal hears at once how commands it left running ended, in the turn that runs
status: accepted
date: 2026-12-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md]
---
## Context

Codex tells the agent only the number of a command that ended after its turn, not which it was or how it ended, and nothing of one the user stopped. The app tells it with the user's next message (ADR 0225). A goal (ADR 0226) goes on
turn after turn without one, for hours, and so went on as if its server or build still ran.

## Decision

- **While a goal runs, the note joins its running turn,** hidden, as soon as the command ends. Reports of nested Sessions already reach a goal that way.
- **It never starts a turn.** Between two of the goal's turns, and for commands that ended before the goal started, the note waits for the next turn's start. If the
  goal is over by then, it goes with the user's next message, as before. `ChatRunner.tellRunningTurn` answers whether a turn took it.
- **It doesn't count as work:** three turns in a row without a tool call still pause the goal.

## Alternatives considered

- **In the goal's objective:** the user reads and edits that, and it would be set again with each command.
- **As an ordinary message:** when the goal has just ended, that starts a turn nobody asked for.
