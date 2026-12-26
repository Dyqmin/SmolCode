---
number: 0220
title: Codex Sessions have side chats, forked as far as the conversation is
status: accepted
date: 2026-12-26
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/codex-facts.md, docs/product/roadmap.md, docs/product/glossary.md]
---
## Decision

Builds on ADRs 0074 and 0218. Side chats work in Codex Sessions as they do in Claude's: the same tab, marker, first-message reminder and "btw: …" title
(`thread/name/set`), hidden from the sidebar.

- **Asked at any time.** The fork has no last turn, so it knows the conversation as far as it is, also in the middle of a turn. The turn goes on in the
  Session. Only the user's own forks keep whole turns (ADR 0218).
- **What it runs with:** the Session's mode, model and effort, as Claude's side chats do.
- **Where it branched:** Codex's lines don't name the one before. The index keeps the place its file goes on from (`<file ID>:<byte>`) where a
  Claude side chat has a line's uuid (`session.sideChatBranchUuid`). It leads to the same row in every Session of the family that has it.
- **No nested Sessions from a side chat.** The thread has its parent's tools, so a call is refused. That now holds after a restart too, for
  Claude's as well: the app only knew the side chats it had started itself.

`/btw` isn't there for Codex, as commands aren't yet.

## Alternatives considered

- **`attachToSource`**, Codex's own way to hide a fork from its lists: refused while another process has the Session open, which is when side
  chats are asked. So Codex's own apps list them, by their title.
- **Whole turns only:** a side chat asked during a long turn wouldn't know what it's about.
