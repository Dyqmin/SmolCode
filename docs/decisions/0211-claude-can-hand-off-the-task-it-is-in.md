---
number: 0211
title: Claude can hand off the task it is in the middle of, and start a nested Session as a fork
status: accepted
date: 2026-12-24
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/product/roadmap.md, docs/product/visual-design.md, docs/architecture/codex-facts.md]
---
## Decision

Follows ADR 0205, which left `context: "fork"` and hand-off out.

- **`hand_off_to_session`** (`title`, `remaining_plan`), ported from the desktop app: when the user writes about something else
  while Claude's task isn't done, the task goes on in a nested Session that is a fork of this conversation, and Claude
  turns to the message here. Only when both are real work: much of the task is left and the message takes more than a few
  steps. A quick question is answered in between, and a correction, or "keep it here", doesn't move anything.
- **It starts at once**, without a card: the user is waiting for an answer, and the task was already theirs. It's a row in the
  transcript like any nested Session, reports back, and can be stopped.
- **`start_session` takes `context: "fork"`** for a task that leans on the conversation. It needs no `background` and keeps the
  parent's model and effort: another model would have to read the whole conversation anew.
- **Same folder**, uncommitted edits included. Claude is told to leave the task's files alone in the parent.
- **Every slot busy:** the task waits, and the fork is cut at the call that moved it, so it doesn't get what was said since.
- **It can't start:** no card. Claude is told so, answers, and goes on with the task itself, so nobody does it twice.
- In the child, the copied cards of the parent are plain lines. Its brief comes after the copied conversation, under "Forked by
  Claude from <parent>".

**Codex** (added 2026-12-26, was ADR 0219) gets `hand_off_to_session` and `context: "fork"` with the same rules and texts. What differs:

- **Cut in the middle of a turn.** The call is made while the parent's turn runs, so Codex takes the conversation as far as it is. Only the user's
  own forks keep whole turns (ADR 0039).
- **A moved task that had to wait** keeps the turn that moved it, to its end, as Codex can't cut inside one. So it may have the answer to the
  user's other message too; its brief says that isn't its task. Claude's is cut at the call.
- **The cut isn't a stop.** Codex writes at the start of such a fork that the parent's turn was interrupted. The transcript leaves that line out.
- **The tools come along,** as Codex keeps them with the thread. The child is told that it can't start or hand off sessions, and a call is
  refused with "Not available in this session".

## Different from the desktop app

- **The tool itself says that quick things stay.** There its description asks for a hand-off on any new message about something
  else, and only the system prompt's general rule keeps quick things in the Session. In a run there Sonnet answered a
  200-word question mid-task without handing off; with that description alone, ours handed off for the same one.
- **From a worktree the fork stays in it.** There it gets a new one from the branch tip, so Claude has to commit first and
  uncommitted edits are left behind. ADR 0205 already chose the same folder by default.
- `context: "fork"` may be combined with a worktree: the CLI can fork into another folder (cli-facts), and the card has the
  switch anyway.
- Claude is told that subagents and background commands don't move.

## Left out

- A nested Session handing off its own task: nested Sessions don't get these tools (one level).

## Alternatives considered

- **Asking first,** like an offer: it would hold up the answer the user is waiting for.
- **A brief instead of a fork:** in the middle of a task, a summary loses what was read and tried.
- **For Codex, waiting for the parent's turn to end** before forking: the parent answers the user's other message in that same turn, so the task
  would stand still meanwhile.
