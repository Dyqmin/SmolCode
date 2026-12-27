---
number: 0156
title: New Sessions start with the model, effort and mode picked last in any Session, but never in Bypass; each Session keeps its mode across restarts, and one with no effort or mode of its own uses the last picks
status: accepted
date: 2026-12-14
decided-by: "@Dyqmin"
affects: [docs/architecture/workspaces.md, docs/architecture/commands.md]
---
## Decision

Amends ADR 0060 (the last model picked for a *new* Session was the next default) and ADR 0103 (effort kept per
Session; the mode kept in memory only).

- **Defaults for new Sessions.** The model, effort and mode picked last, under any Session's composer (or with
  `/model`), are what a new Session starts with: its draft shows them and its first start passes `--model`,
  `--effort` and `--permission-mode`. Kept in the app's defaults (`newSessionModel`, `newSessionEffort`,
  `newSessionMode`). Plan isn't kept as a default: it's picked for a task (ADR 0072).
- **Per Session.** The mode picked for a Session is kept across restarts in the app's defaults
  (`sessionModes`), like its model and effort, and passed as `--permission-mode` when it starts again.
- **No choice of its own.** A Session whose effort or mode was never picked here shows and starts with the
  ones picked last (`--effort`, `--permission-mode`), no longer the ones its last reply recorded, which it then
  didn't start with. With no last pick either, it shows the recorded ones as before. Its model is unchanged:
  the last reply's, passed only once picked.

Nothing is written to `~/.claude` (principle 2): the CLI's own `defaultMode` and model settings are left alone.

**Bypass permissions holds only for the Session it was picked in** (added 2026-12-22, was ADR 0183; also amends ADR 0103, where ⇧⇥ cycled through every mode):

- **Not a last pick.** Picking Bypass isn't saved in `newSessionMode`, like Plan: other Sessions keep starting in the
  last other mode picked. A Bypass saved there by an earlier version is ignored.
- **Per Session as before.** The Session it was picked in keeps it, across restarts too, and its side chats inherit it.
- **⇧⇥ skips it.** Bypass is picked in the mode menu only (a click or its number); ⇧⇥ from Bypass goes to Auto.

## Why

@Dyqmin: "i always have to select model effort and mode. it isn't preselected. it should be saved". A model
picked in a running Session didn't become the next default, effort and mode had no default at all, and the mode
was lost on restart. Asked whether a Session with no choice of its own should start with what it showed or with
the last picks: "with your last picks".

One pick made every new Session, and every old one with no mode of its own, start without permission checks, and a few
⇧⇥ presses could get there unnoticed. Turning the checks off should be a deliberate choice for one Session. Found in the
design audit of 2026-12-22.

## Limits

- A Session running in the terminal or another app shows the last picks too, not the mode it runs in there.
- A Session that already got Bypass from the last pick has it stored as its own and keeps it until another mode is
  picked there: it can't be told apart from one where Bypass was chosen.
