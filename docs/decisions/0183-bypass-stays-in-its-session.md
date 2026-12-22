---
number: 0183
title: Bypass permissions holds only for the Session it was picked in, and ⇧⇥ skips it
status: accepted
date: 2026-12-22
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/workspaces.md, docs/architecture/commands.md]
---
## Decision

Amends ADR 0156 (the mode picked last starts new Sessions and those with no mode of their own) and ADR 0103 (⇧⇥ cycles
through every mode).

- **Not a last pick.** Picking Bypass isn't saved in `newSessionMode`, like Plan: other Sessions keep starting in the
  last other mode picked. A Bypass saved there by an earlier version is ignored.
- **Per Session as before.** The Session it was picked in keeps it, across restarts too, and its side chats inherit it.
- **⇧⇥ skips it.** Bypass is picked in the mode menu only (a click or its number); ⇧⇥ from Bypass goes to Auto.

## Why

One pick made every new Session, and every old one with no mode of its own, start without permission checks, and a few
⇧⇥ presses could get there unnoticed. Turning the checks off should be a deliberate choice for one Session. Found in the
design audit of 2026-12-22.

## Limits

- A Session that already got Bypass from the last pick has it stored as its own and keeps it until another mode is
  picked there: it can't be told apart from one where Bypass was chosen.
