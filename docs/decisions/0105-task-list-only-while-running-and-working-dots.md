---
number: 0105
title: One Task list, only while its turn runs; the running step shows its description, a timer and working dots
status: accepted
date: 2026-12-03
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md, docs/product/glossary.md, docs/product/principles.md, docs/product/visual-design.md]
---
**Changed since** (noted 2026-12-28): a running step's title shines instead of showing working dots (ADR 0155).

## Decision

Supersedes ADR 0104's Task list display (the rows, the fold and the headless opt-in stay); amends the
principles' motion rule (ADR 0067's single exception).

**Task list, like the desktop app.** Only one list is shown: the newest Task list row, at the place of its
latest update, when that update is in the last turn and the turn is running (the Session's Attention state is
working or needs you, so it holds for turns run here, in the terminal or by another app). Earlier lists are left
out, not collapsed, and the list goes when the turn ends.

**Running step.** While a turn runs, the last step group's tool call still waiting for its result makes the
group read as that step:

1. its own `description` input ("Staging app and wiring files and committing"), else the group's summary;
2. the time since its line was written, whole seconds ("11s", "1m 44s");
3. four **working dots** in a square instead of the group's symbol, lighting up clockwise once a second, in a
   new palette color `activity` (Claude's coral, `#D97757`; light `#C15F3C`). Under Reduce Motion they stand still.

A tool call still streaming in shows the dots with its summary ("Working" before its name arrives).

## Why

@Dyqmin, comparing with the desktop app: "i wanna keep claude code desktop behavior" (its history shows no
checklists). On the dots: "yes principles say that but this animation does not break the focus. it gives a clear
feedback for user that something's happening so it actually improves UX." Principles now name two looping
exceptions.

## Limits

- The desktop's running line is in the present tense ("Switching to master…"); the tool call carries one
  `description`, shown as written.
- A long-running step's line and timer were checked by a unit test, not in a live turn.
