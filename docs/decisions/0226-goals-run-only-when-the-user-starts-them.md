---
number: 0226
title: A goal is one long turn that only the user starts, and whatever halts it leaves it paused
status: accepted
date: 2026-12-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/commands.md, docs/architecture/codex-facts.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/product/requirements.md, docs/product/roadmap.md]
---
## Context

Codex and Claude Code both have `/goal`: the agent goes on, turn after turn, until the goal is met. In both, stopping the turn leaves the goal active, so the
next message sets it off again; in Codex, so does reopening the Session. Neither has a limit by default, and neither says in its file, in a way both share,
how a goal ended.

## Decision

- **A goal runs only after the user sets or resumes it.** Stop, a refusal that ends the turn, an error, quitting or a crash leave it paused. A message to a
  paused one gets an ordinary reply; a message to a running one joins the work. "Pause" lets the turn finish, Stop doesn't.
- **To the app it's one long turn.** The Runner stays `running` between the harness's turns, so there is one mark and one sound at its end, no idle timeout,
  and one of the running Sessions' slots. "Needs you" only for approvals, questions and a goal that's blocked.
- **The app owns the goal:** objective, state, reason, working time, limit, how it ended. A driver only sets it and halts it. Claude Code has no pause, so
  there it's `/goal clear`, and resuming sets the goal again.
- **No time limit unless the user picks one** in the popover; then it pauses after that much work, without what it waited for the user or slept. It always pauses
  after three turns in a row without a tool call. A goal that goes in circles but runs commands ends only at the plan's usage limit.
- **One pill under the field** ("Goal · 42 min") with everything in its popover. In the transcript: the command once, a line per turn, and how it ended. It says
  "reports the goal met", as nobody else checked.
- **Not in nested Sessions yet.** Their reports join their parent's running goal. A fork has no goal. A rewind leaves it paused.

## Alternatives considered

- **Stop ends only the turn,** as the harnesses have it: "stop, then ask why" would set the goal off again.
- **A limit of 2 hours by default** (built first, dropped the same day): a guess, neither harness has one, and a goal left alone overnight would be found paused.
- **A token budget** (Codex has one): Claude Code has none, Codex's count leaves out cached input, and people know how long they'll be away, not how many tokens that is.
- **Asking now and then whether to go on:** defeats a goal left alone.
- **Showing each turn's end** as any other: a mark every few seconds.
