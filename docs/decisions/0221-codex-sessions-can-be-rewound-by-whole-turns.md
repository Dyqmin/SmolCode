---
number: 0221
title: Rewind and Edit work in Codex Sessions, by whole turns, when the next prompt is sent
status: proposed
date: 2026-12-26
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/codex-facts.md, docs/product/roadmap.md, docs/product/glossary.md]
---
## Decision

Builds on ADRs 0059, 0182 and 0218. Rewind and Edit on your messages work in Codex Sessions as they do in Claude's: the same question, the message
and its images back in the composer, "Rewound" with Undo.

- **Nothing changes until the next prompt.** Its launch resumes the thread, then sends `thread/revert` with the first turn to take away, then the
  prompt. If Codex refuses, the prompt goes back to the composer and the rewind still waits.
- **Whole turns only.** A message you sent while a turn ran can't be rewound to or edited: Codex would take away the message that began the turn too.
  The app says so when Rewind or Edit is pressed, before anything is typed.
- **Files stay as they are,** and the question says that Codex doesn't undo file changes. There's no "Rewind Conversation and Code".
- **Not the first message,** as with Claude's.
- **The transcript moves to the new file** the thread goes on in, once that has been read. Steps you opened stay open.
- **Forks and side chats made from a removed turn** keep it and go on. A side chat's marker goes under the last row that's left, as with
  Claude's: it's the way to open it. Not in a fork that takes away a turn it inherited, as the file doesn't say whose side chat it was.

## Alternatives considered

- **Reverting when the button is pressed:** starts a process for something that may be undone, and Codex has no way back.
- **Rewinding to the start of the turn** for a message sent during one: takes away more than was asked.
- **Hiding the buttons on such a message:** the user wouldn't learn why, and every row would have to know its turn.
- **The first message too:** Codex can take away every turn and keep the thread, but side chats and forks are found by the first message, so the
  Session's side chats couldn't be opened any more. Fork on it starts anew.
- **Restoring files from the diffs in the transcript:** changes made by commands aren't in it, so it would restore only some of them.
