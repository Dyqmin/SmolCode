---
number: 0206
title: A nested Session's requests can be answered in its parent, and the parent's Claude can message it
status: accepted
date: 2026-12-24
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/cli-facts.md, docs/product/glossary.md, docs/product/roadmap.md, docs/product/visual-design.md]
---
## Decision

Follows ADR 0205.

- **Requests:** the first approval or question a child waits for also shows above its parent's composer, as the same card with
  "Request from <child>" on top. Answering it there or in the child is the same answer. The parent's own requests come first.
  - Return doesn't answer it: the card can appear while the user is busy with the parent.
  - A plan only offers Open Session: it's read, commented on and decided where it was written.
  - The parent doesn't become "needs you": the child already does, one row below it.
  - The parent's Claude isn't told the answer.
- **Messages:** an App tool `message_session` sends a follow-up to a child, by id or name. An idle child gets it at once, a
  busy one when its turn ends, several as one turn. That turn is one the app gave the child, so its report comes back as a
  note and counts towards the five note turns in a row.
  - Undelivered messages are kept in `nested_note`, addressed to the child. After a relaunch they go out at the next turn's end.
  - The child sees who wrote it: a hidden line says it's from Claude, not the user, and can't approve anything. Its row says
    "Message from Claude in <parent>" over a hairline card, not the user's bubble.
  - A message that can't be delivered is dropped and the parent is told.

## Different from the desktop app

- It forwards the CLI's own `SendMessage`. Ours is a tool of the app: the app runs the child and has to know about the message, to
  hold it for a slot and to bring the report back.

## Left out

- Children messaging their parent by themselves: their report does that.
- Stopping or archiving a child from the parent's Claude.

## Alternatives considered

- **Sending into a running turn:** the CLI would take it mid-turn, but its report could then no longer be told from the one
  the child was already writing.
