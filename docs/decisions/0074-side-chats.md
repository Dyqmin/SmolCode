---
number: 0074
title: Side chats are forks shown in a panel beside the Session, hidden from the sidebar and marked in the transcript where they branched
status: accepted
date: 2026-11-29
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md, docs/architecture/commands.md, docs/architecture/layouts.md, docs/architecture/read-model.md, docs/architecture/cli-facts.md, docs/architecture/runners.md, docs/architecture/codex-facts.md, docs/product/roadmap.md]
---
**Changed since** (noted 2026-12-28): side chats are tabs of the side pane, not a panel of their own (ADR 0194).

## Decision

**What a side chat is.** Like the desktop app's Side chat (⌘;), a side chat is a fork of the Session as it is
now (`--resume <parent> --fork-session --session-id <new>`, ADR 0039), started to ask something on the side.
It's a full Session: it knows the conversation so far, can use tools, keeps its history, and runs its own
process while it's used (the idle timeout stops it as usual). Nothing in it changes the Session.

**Recognising them.** The first message of a side chat starts with a system reminder saying the Session was
forked "to ask something on the side" (`SideChatMarker`). The desktop app writes one (cli-facts, "Side
questions"), and this app writes its own with the same phrase, so both kinds are found the same way:
`EntryMetadata.opensSideChat`, then `session.isSideChat` and `session.sideChatBranchUuid` (the opening line's
`parentUuid`, the parent's line it branched after; migration `v12-side-chats`, which re-reads only Sessions
that have forks). A desktop side chat that was opened but never asked anything has only the title "Side chat";
it's a side chat with no branch point, and nothing shows it. The reminder never shows: prompts drop
`<system-reminder>` spans (read-model, `v8-system-reminders`).

**Where they show.**
- **Not in the sidebar or Session search,** and not counted as forks: the queries leave `isSideChat` out.
- **In the transcript,** under the row they branched after (the last row starting at or before the branch
  line): a hairline with a quiet caption, "Side chat · <question>", in secondary text with the side chat
  symbol, no card and no color. Several at one spot stack. The one open in the panel is a shade stronger.
  Clicking opens it. A side chat whose branch line isn't in this file (made from another member of the fork
  family) gets no marker here.
- **In the Side chat panel** (component `sideChat`, beside the Session, ⌘; or Session ▸ Show Side Chat): a
  tab per side chat, + for a new one, close. It shows the side chat's own conversation (the copied lines are
  hidden, `TranscriptModel.hiddenBefore`) with the usual rows, approvals and stop, and a field: "Ask on the
  side…" for a new one, "Follow up…" in an open one. Its width is resizable (300–720 pt, remembered). An
  approval a side chat waits for makes its Session "needs you".

**Starting one.** The panel's field, `/btw <question>` (a native command; without a question it opens the
panel on a new side chat), or Session ▸ New Side Chat. The first prompt is the reminder plus the question;
once the process runs, `rename_session` (`source: "host"`) titles it "btw: <question>", like the desktop app.
It isn't filed in a Section (ADR 0049).

**Codex** (added 2026-12-26, was ADR 0220) has side chats with the same tab, marker, reminder and title, hidden from the sidebar. What differs:

- **The fork has no last turn,** so it knows the conversation as far as it is, also in the middle of a turn, which goes on in the Session. Only
  the user's own forks keep whole turns (ADR 0039).
- **Where it branched:** Codex's lines don't name the one before. The index keeps the place its file goes on from (`<file ID>:<byte>`) where a
  Claude side chat has a line's uuid. It leads to the same row in every Session of the family that has it.

For every harness: a side chat runs with the Session's mode, model and effort, and starts no nested Sessions, also after a restart.

## Why

@Dyqmin asked for the desktop app's Side chat, and noticed that the desktop app doesn't list side chats
under their Session like forks; they wanted them told apart, with a gentle mark in the transcript where one
was opened. The desktop app marks them only in its own store (`spawnedFrom.sideSession`), so the reminder
in the JSONL is what this app can read, and it covers side chats from both apps.

## Replaces / alternatives considered

- **The headless `side_question` control request** (what the TUI's `/btw` uses; cli-facts): no extra process
  and it works mid-turn, but no tools, no history in the JSONL, and no usage reported. Proposed first; the fork
  model was chosen to match the desktop app and keep side chats.
- **Side chats as ordinary forks in the sidebar:** what ADR 0039 did by accident; noisy, and unlike the
  desktop app.
- **Reading the desktop app's store to recognise its side chats:** a private, undocumented file of another
  app; the reminder in the JSONL is enough.
- **One side chat per Session:** the desktop app keeps several as tabs; so does the panel.
- **Inserting marker rows into the transcript table:** row indexes would no longer match the outline; the
  marker is drawn inside the row it follows (its height is measured with it).
- **`attachToSource`**, Codex's own way to hide a fork from its lists: refused while another process has the Session open, which is when side
  chats are asked. So Codex's own apps list them, by their title.
- **For Codex, whole turns only:** a side chat asked during a long turn wouldn't know what it's about.

## Risk

The phrase is the desktop app's wording; if it changes, its new side chats show as plain forks again. Ours keep
working. `rename_session` is undocumented (probed with CLI 2.1.332).
