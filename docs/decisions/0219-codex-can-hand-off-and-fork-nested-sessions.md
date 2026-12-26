---
number: 0219
title: Codex can hand off the task it is in the middle of, and start a nested Session as a fork
status: accepted
date: 2026-12-26
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/codex-facts.md, docs/product/roadmap.md, docs/product/glossary.md]
---
## Decision

Amends ADR 0216, which left both out, now that Codex Sessions can be forked (ADR 0218). Codex gets `hand_off_to_session` and `context: "fork"` with
the rules and texts Claude has (ADR 0211). Picking a child's model stays out.

- **Cut in the middle of a turn.** The call is made while the parent's turn runs, so this fork has no last turn: Codex takes the conversation as
  far as it is. Only the user's own forks keep whole turns.
- **A moved task that had to wait** keeps the turn that moved it, to its end, as Codex can't cut inside one. So it may have the answer to the
  user's other message too; its brief says that isn't its task. Claude's is cut at the call.
- **The cut isn't a stop.** Codex writes at the start of such a fork that the parent's turn was interrupted. The transcript leaves that line out.
- **The tools come along,** as Codex keeps them with the thread. The child is told that it can't start or hand off sessions, and a call is
  refused. The refusal now says "Not available in this session", as the user needn't have turned anything off.
- Only Codex Sessions started from now on have the new tool and input (ADR 0215).

## Alternatives considered

- **Waiting for the parent's turn to end** before forking: the parent answers the user's other message in that same turn, so the task would stand
  still meanwhile.
