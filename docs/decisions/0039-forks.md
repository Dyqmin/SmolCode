---
number: 0039
title: Forks are grouped under the original and can be started from a Session or a reply
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md, docs/architecture/runners.md, docs/architecture/workspaces.md, docs/architecture/read-model.md, docs/architecture/codex-facts.md, docs/product/roadmap.md]
---
**Changed since** (noted 2026-12-28): the floating fork button on a reply is gone; Fork is in the bar under the message (ADR 0059).

## Decision

**Showing forks.** A fork's file starts with a copy of its parent's lines, same uuids (cli-facts, "Forks"),
so every Session of a family shares the uuid of its first user line. The index stores it (`rootUuid`) and the
file's creation time (`bornAt`, migration `v7-forks`). In the sidebar the family's oldest file is the
original: it keeps its place, and the other members are listed under it with a disclosure, one level deep
like the desktop app, expanded by default. A fork shows a branch symbol; the original shows the number of
forks. Prompt search lists a copied prompt once.

**Starting forks.** "Fork Session" (sidebar row menu, Session menu) and "Fork from Here" (a branch button
that appears when hovering a reply) open a new Session in the composer, like New Session; its first prompt
runs `--resume <parent> --fork-session --session-id <new>` (`SessionLaunch.fork`), plus
`--resume-session-at <reply uuid>` for "Fork from Here". Forks from a reply always run headless (the flag is
`-p` only).

**Codex** (added 2026-12-26, was ADR 0218) has the same actions, preview and "Forked from" line (ADR 0176). Nothing runs until the first prompt; then
the fork's own process sends `thread/fork`. What differs:

- **Whole turns only.** Codex forks after a turn, not after a message. Fork on a reply keeps the turn it's in. When you wrote again during that
  turn, forking from before that message is refused, as the fork would have it too.
- **The turn is fixed when the fork is made,** also for "Fork Session": the last one that is over. So the preview shows exactly what the fork will
  have, also when the parent goes on before the first prompt.
- **What it runs with:** the parent's model and effort, and the mode picked last. Never the parent's Bypass. App tools are the parent's, as Codex
  keeps them with the thread (ADR 0142).

For every harness: Fork on the first message is a new Session with the parent's agent, not the one picked last.

## Why

- @Dyqmin asked for forks to work and look like the desktop app, which lists forks under the Session they
  came from.
- No line says "forked from", and `--fork-session` rewrites the copied lines' `sessionId`, so the shared first
  uuid is the only sign that works for forks made by the desktop app and by the CLI.

## Replaces / alternatives considered

- **Detect forks by a foreign `sessionId` on copied lines**: only works for desktop forks.
- **Store fork links the app creates**: misses forks made elsewhere; the uuid works for all.
- **Forks as their own nested tree** (fork of a fork under its fork): the desktop app shows one level.
- **"Fork from Here" in the reply's context menu**: right-click belongs to the selectable text.
- **For Codex, cutting inside a turn** by leaving out what follows: Codex has no way to, and the app never writes its files.
- **For Codex, forking when the button is pressed:** starts a process, and leaves a thread behind when nothing is sent.

## Risk

`--resume-session-at` is a hidden flag (reported to @Dyqmin, recorded in cli-facts). If it changes, "Fork
from Here" fails visibly; "Fork Session" doesn't use it.
