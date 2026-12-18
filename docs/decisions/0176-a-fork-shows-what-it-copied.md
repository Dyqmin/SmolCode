---
number: 0176
title: A fork shows the conversation it copied and a "Forked from" line where it branched
status: accepted
date: 2026-12-18
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md, docs/architecture/workspaces.md, docs/architecture/read-model.md]
---
## Decision

Amends ADR 0039 (what a fork shows before and after its first prompt).

- **Before the first prompt.** A fork still runs nothing until its first prompt (`--fork-session` copies the lines
  then). Until then its transcript is a preview: a `TranscriptModel` on the parent's file (`ForkPreview`), cut after
  the line the fork keeps last ("Fork from Here", "Fork" on your message: `--resume-session-at`'s uuid, found by
  `TranscriptOutlineBuilder.offset(ofLine:)`), or all of it ("Fork Session"). It's read once, not watched: it shows
  the parent as it was when the fork was made. Nothing in it can be rewound or edited; forking from one of its rows
  forks the parent. The "Fork of …" placeholder is gone; the top bar names it "<parent> (fork)", like the desktop
  app.
- **The swap.** When the first prompt makes the fork's file and the index lists it, a model on the fork's own file is
  read in full and then replaces the preview, so the conversation never blinks out.
- **"Forked from <parent>".** A line under the last row the fork copied, like the desktop app's, without its time;
  the parent's name is a link that opens it (switching Workspace if needed). Under the preview's last row while the
  fork hasn't started; for a started fork, under the row before its first prompt after the last copied one, or the
  last row while it has none (a desktop fork with no turn of its own).
- **Where a started fork came from** (`SessionIndexStore.forkOrigin`): no line says "forked from" (cli-facts,
  "Forks"), so the index works it out. Older members of the family (`ForkFamilies.isOlder`, side chats left out)
  give the copied prompts; the parent is the oldest older member that has the fork's last copied prompt, so a fork
  of a fork names that fork. A fork made here knows its parent and keeps it. It's read when the Session opens.

## Why

- @Dyqmin: forking showed only "Fork of <name>", and the conversation seemed lost; the desktop app opens the fork
  with the whole conversation and "Forked from <parent> now" under it.
- The app can't make the fork's file itself (never writes to `~/.claude`), and starting `claude` to make it would
  spend a turn: a preview of the parent's file shows the same thing until the CLI makes the file.
- The prompts the index already keeps tell a family's members apart, for forks made here, by the CLI or by the
  desktop app alike.

## Replaces / alternatives considered

- **Make the fork at once** (`fork_conversation` control request, or a run with a prompt): unprobed, or costs a
  turn, and breaks "nothing runs until the first prompt".
- **Store the parent of forks made here**: misses forks made elsewhere and the marker after a restart.
- **Watch the parent in the preview**: a parent still working would grow the preview, and the prompt count the
  pending prompt is matched by would move with it.
- **The fork in the sidebar before its first prompt** (the desktop app lists it at once): not done; new Sessions
  aren't listed before their first prompt either.

## Risk

The parent is a guess for forks not made here when two older members hold the same last prompt (two forks from the
same point): the older one is named. The marker's place needs the parent's prompts in the index; a prompt of images
only isn't indexed, so a fork whose copied part ends with one places the line a little early.
