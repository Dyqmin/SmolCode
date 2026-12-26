---
number: 0216
title: Codex can start nested Sessions too, which run with Codex; without forks and hand-off
status: accepted
date: 2026-12-26
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/codex-facts.md, docs/product/roadmap.md, docs/product/glossary.md]
---
## Decision

Builds on ADRs 0205, 0206 and 0215. A Codex Session gets `start_session`, `dismiss_task` and `message_session`, with the same cards, reports,
limits and Settings switch as Claude's.

- **A nested Session has its parent's harness,** and starts with its mode, model and effort. These don't count as the user's last picks.
- **What the tools leave out for Codex:** `context: "fork"` and `hand_off_to_session`, as the app can't fork a Codex Session yet, and `model`:
  nothing tells which Codex model is the cheaper one. The user can still pick any in the card's Options. An `effort` is taken when it's
  one of the parent model's, at or below the parent's; `permission_mode` is one of Codex's three, not looser than the parent's.
- **An open offer is a live row.** Codex writes a call to its file only once it's answered, so until then the card takes the place of the live
  call. Afterwards the call's own row has it, as with Claude. Codex waits without a time limit (15 minutes tried), but the model wakes up now
  and then while it does.
- **The rules for the tools together end `start_session`'s description.** Codex has no field for them, and refuses a thread
  whose namespace description is longer than 1024 characters.
- **Notes and reminders in front of the user's message** are hidden for Codex files too. The report's "last message" is the turn's last
  `agentMessage`.
- **Texts name the agent** ("Started by Codex", "Message from Codex in …").

Found on the way, for Claude too: a nested Session got the nested Session tools in the process it started with, though it should have none (ADR
0205). With Codex it would have kept them for good.

## Alternatives considered

- **Choosing the harness per nested Session** (Claude starts a Codex one, or the other way round): not now. It needs a choice on the card and
  rules for what the other harness's model and mode become.
- **`developerInstructions` for the rules:** may replace the ones in the user's own Codex config; not tried.
