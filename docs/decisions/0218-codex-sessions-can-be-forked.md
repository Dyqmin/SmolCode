---
number: 0218
title: Codex Sessions can be forked, between turns, from a turn fixed when the fork is made
status: accepted
date: 2026-12-26
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/codex-facts.md, docs/product/roadmap.md, docs/product/glossary.md]
---
## Decision

Builds on ADRs 0039, 0176 and 0213. "Fork Session", and Fork on a reply or on your message, work for Codex Sessions, with the same preview and
"Forked from" line. Nothing runs until the first prompt; then the fork's own `codex app-server` sends `thread/fork` instead of `thread/start`.

- **Whole turns only.** Codex forks after a turn (`lastTurnId`), not after a message. Fork on a reply keeps the turn it's in. When you wrote again
  during that turn, forking from before that message is refused, as the fork would have it too.
- **The turn is fixed when the fork is made,** also for "Fork Session": the last one that is over. So the preview shows exactly what the fork will
  have, also when the parent goes on before the first prompt. A turn that still runs is left out.
- **What it runs with:** the parent's model and effort, and the mode picked last. Never the parent's Bypass.
- **App tools:** the parent's, as Codex keeps them with the thread. A fork of a Session without them has none.
- **Fork on your first message** is a new Session with the parent's agent. It took the one picked last for new Sessions, also when forking a
  Claude Session.

Not yet: side chats, a nested Session with `context: "fork"`, and hand-off.

## Alternatives considered

- **Cutting inside a turn** by leaving out what follows: Codex has no way to, and the app never writes its files.
- **Forking when the button is pressed:** starts a process, and leaves a thread behind when nothing is sent.
