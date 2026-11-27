---
number: 0039
title: Forks are grouped under the original and can be started from a Session or a reply
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/glossary.md, docs/architecture/runners.md, docs/architecture/workspaces.md, docs/architecture/read-model.md]
---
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

## Risk

`--resume-session-at` is a hidden flag (reported to @Dyqmin, recorded in cli-facts). If it changes, "Fork
from Here" fails visibly; "Fork Session" doesn't use it.
