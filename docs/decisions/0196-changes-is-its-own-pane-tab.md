---
number: 0196
title: Changes is a side pane tab of its own, with the Session's and git's changes; Files keeps the tree
status: accepted
date: 2026-12-23
decided-by: "@Dyqmin"
affects: [docs/architecture/files.md, docs/architecture/layouts.md, docs/architecture/read-model.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

Amends ADRs 0145 and 0194: the Files · Session · Git switch goes.

- **Changes** is a pane tab beside Files. A two-part switch, **Session · Git**, sits above its list of changed files. Session is
  the default; the choice holds for the app's run.
- **⇧⌘D** (Session ▸ Show Changes) opens it, switches to it, or closes the pane when it's showing, on the list last used. The
  environment card's Changes row and "Show diff" open it on Session.
- **Open diffs are tabs in Changes' second row**, and open files in Files'. Each diff keeps the base it was opened with. A diff tab
  loses its accent color and ±, since every tab there is a diff; a file open from both lists has Session or Git after
  its name.
- **The diff's controls** are on its path's row. The path is cut first; where they don't fit, they're in the ⋯ menu. The path is
  plain text, with no folder popovers.
- **Open File** goes to the Files tab, at the lines in view. A code comment's or attached code's chip shows its line in the
  diff when Changes is showing that file, else in Files.
- **Each tab has its own `FilesModel`**: its open files, its folder watcher, its attach and detach. Changes doesn't list the
  folder. Highlighting is one file at a time across both.
- **While hidden, Changes** runs no git and reads nothing again; it catches up when it shows.

## Why

@Dyqmin wants reviewing changes to be a place of its own, as in Claude Code desktop. One list with three modes also hid the tree
whenever changes showed, and mixed files and diffs in one row of tabs.

Two models rather than one shared: with one, closing either tab would have to spare the other's data, and which file is
selected, scrolled to and diffed would all need to be kept twice anyway.

Measured (Release, against b207724): a window resize with Files open takes 6.2 ms a frame against 6.4, and 6.9 with Files,
Changes and a side chat built.

## What it costs

- With both tabs built, the text of two files is held instead of one, and the folder has two watchers.
- Up to 8 open files in each tab, instead of 8 in all.
- A file and its diff are no longer one click apart in the same row.

## Alternatives considered

- **Git and Session as two pane tabs:** two more names in the bar for what is one question, what changed.
- **One diff at a time, without tabs:** it would change what's being read on every click in the list.
