---
number: 0059
title: Hover actions under messages; Rewind and Edit continue the same Session from an earlier message
status: proposed
date: 2026-11-28
decided-by: Claude (requested by @Dyqmin; probes pending)
affects: [docs/product/glossary.md, docs/architecture/read-model.md, docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/product/review-notes.md]
---
## Decision

Narrows ADR 0039 (where "Fork from Here" lives) and adds Rewind and Edit, like the desktop app.

**Action bars.** Hovering anywhere in a reply group (the rows between two prompts) shows a quiet bar under the
group's last row: Copy (the reply's Markdown), Fork from here, and when it was written ("8 hours ago").
Hovering your message shows a bar under it, trailing: the time, Fork, Rewind, Edit, Copy. The bars always take
their space, so hovering never moves the transcript, and they fade in without motion. The old floating
fork button in the reply's corner is gone. VoiceOver gets the same actions as named row actions. The desktop
app's Pin and Read aloud aren't ported.

**Fork from your message.** A fork that keeps the conversation up to the line before the message
(`--resume-session-at <that line>`, as in ADR 0039), with the message in the composer. Forking from the first
message starts a new Session in the same folder with the message as its draft.

**Rewind.** Asks first: "Rewind Conversation" or, when the CLI saved a file checkpoint for that message
(`file-history-snapshot` with its `messageId`), "Rewind Conversation and Code". Code runs a one-off
`claude -p --resume <id> --rewind-files <message uuid>`. The idle process stops, the rest of the
conversation is hidden, and the message goes back into the composer, with Undo until the next message. The
next message launches `--resume <id> --resume-session-at <line before the message>` (`SessionLaunch.rewind`)
on the **same** Session. Nothing is written until then, and only by the CLI.

**Edit.** The bubble becomes a text field in place. Send rewinds the conversation (not the code) and sends the
new text. The first message can't be rewound or edited (nothing to continue from).

**Branches in the transcript.** The CLI leaves a rewound branch in the file. A user line whose `parentUuid`
isn't the previous line starts a new branch, and the outline drops the rows after its parent. That's how the
TUI's own rewinds read, too.

**Checkpoints in headless runs.** `-p` saves no file checkpoints unless `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING`
is set (what the Agent SDK sets for `enableFileCheckpointing`). Headless spawns now set it, through a new
`SpawnRequest.addedEnvironment` that is applied after the `CLAUDE_CODE_*` scrub.

Rewind and Edit always run headless: `--resume-session-at` is `-p` only. They're unavailable while a turn
runs or while the Session's terminal is open, and switching to the terminal drops a pending rewind.

## Why

- @Dyqmin asked for the fork button to move under the message and for Rewind and Edit, as in the desktop app
  (hover bars under reply groups and prompts).
- Continuing the same Session keeps the sidebar, Section and title; a fork would scatter one conversation
  into several.
- Hiding the old branch matches the TUI and desktop: the abandoned replies are no longer the conversation.

## Replaces / alternatives considered

- **The `rewind_conversation` / `rewind_files` control requests** in a live process (the desktop app's
  path, found in the binary): no restart, but their responses are unknown and unprobed. Relaunching with
  the flag reuses the path forks already use. Worth revisiting once probed.
- **Rewind by forking** (`--fork-session --resume-session-at`): verified, but it leaves a new Session per edit.
- **Edit in the composer** instead of in place: simpler, but less like the desktop app.
- **Hover button floating on the reply** (ADR 0039): only for replies, and it covered the text.

## Risk

`--resume-session-at` without `--fork-session`, `--rewind-files` and the checkpoint variable are undocumented
and **not probed yet** (the persisted probe they need was blocked; cli-facts "Rewind"). If the CLI forks or
refuses instead, Rewind and Edit fail visibly ("Couldn't start claude …" / "Couldn't restore code: …"); Fork
doesn't depend on them.
