---
number: 0095
title: The changes open as a sheet over the content, a tab per file; diff comments are dropped
status: superseded by 0145
date: 2026-12-01
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/architecture/layouts.md, docs/product/visual-design.md, docs/product/glossary.md]
---
## Decision

Supersedes ADR 0073 (and with it the comments of ADR 0071). Part of the redesign after the "Claude Code UI —
minimal" design; Dominik chose the sheet and to drop comments.

- The diff view (component `diffView`) is no longer a child of the `mainSurface` toggle: the default Layout
  puts it in the content overlay's `trailing` slot, and it draws a **sheet** over the content panel's trailing
  side while open (`AppModel.changesOpen`): at most 720 pt wide, the panel's height under the header, an
  opaque raised panel.
- Inside: a **tab per changed file** (name, monospaced, with its `+N −M`), a close button (Esc), the file's
  path relative to the Session's folder, then that file's edits in the `DiffTable` (unchanged drawing: line
  numbers from the file on disk, lazy rows, highlighting off the main thread).
- Opened from the header's changes count, an edit step's "Show diff" or a Catch-up card file (that file's tab).
  Selecting another Session closes it. Esc in the composer closes it before it can stop a turn.
- **Diff comments are removed**: no `+` on lines, no editor, no pending cards above the composer, nothing put
  in front of the next prompt. "Copy Line" stays in a line's context menu.
- `mainSurface` is now `[transcript, terminal, planView]` (`planSurface` is 2).
- Left out for now (Dominik): "Revert file" and "Open in editor".

## Why

The design shows changes as a side sheet you glance at without leaving the transcript. Comments weren't in it,
and Dominik chose to drop them rather than carry them into the sheet.

## Consequences

- Only one file shows at a time; the old summary row (N files changed) is gone, the counts are on the tabs and
  in the header.
- The desktop app's diff comment prompt format stays recorded in cli-facts, unused.
