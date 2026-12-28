---
number: 0145
title: The Files panel lists the files, the Session's changes or git's, and opens a changed file's diff in a tab of its own with unchanged lines folded; the changes sheet and the tree's filter go
status: accepted
date: 2026-12-10
decided-by: "@Dyqmin"
affects: [docs/architecture/files.md, docs/architecture/read-model.md, docs/architecture/layouts.md, docs/architecture/overview.md, docs/product/glossary.md, docs/product/visual-design.md, docs/product/roadmap.md]
---
**Changed since** (noted 2026-12-28): the Files · Session · Git switch is gone; Changes is a side pane tab of its own (ADR 0196).

## Decision

Supersedes ADR 0095 (the changes sheet). Dominik asked for the diffs to live in the Files panel, with three views of
its list (the tree, the Session's diffs, git's diffs), the tree first, and for the filter field to go for now.

- **The switch:** the tree pane's filter field is replaced by a segmented control, **Files · Session · Git**
  (`FilesModel.Mode`), Files selected by default; the choice holds for the app's run (not saved). One outline shows
  all three lists and keeps each one's scroll position.
- **Session:** the files the Session edited, from its transcript (`FileChanges`, as before), sorted by path. A
  file outside the Session's folder is listed by its absolute path and opens like the others.
- **Git:** what differs from `HEAD` (staged and not; the empty tree before the first commit), from
  `git diff --numstat` and `--name-status` (`-z --relative --no-renames --no-ext-diff --no-textconv`), sorted
  by path, then the untracked files (`git ls-files --others --exclude-standard`) folded under one
  **Unversioned Files** row with their count, closed until opened (a folder can hold thousands). Their rows are
  made when it opens, and each counts its lines (`+N`) when it shows, off the main thread, again when its date
  changes. Listed again when the folder changes, like the tree, one git run at a time (another after it if the
  folder changed meanwhile).
- **A row:** the file-type icon and the file name (the tree's), its folder on a second line under it, tertiary, a step smaller and cut in the
  middle (asked for the name alone; the folder was added so files of the same name, a `CLAUDE.md` per module, tell apart; under the name since
  2026-12-10, was ADR 0154: beside it, a long folder wrapped into the next row). A row with a folder is as tall as its two lines at `type.ui`
  plus 4 pt above and below, never under 24 pt. The path is its tooltip, and `+X −Y` at its trailing end in the diff colors; a deleted file is struck through, dimmed and shows only
  `−Y`; a new or untracked one only `+X`. A binary file shows no counts.
- **Opening one** opens its **diff tab** (against that list's base), scrolled to its first change. A diff tab keeps
  showing its diff whatever the list shows; the same file opened from the tree is a tab of its own, as it is, as
  in JetBrains' IDEs (the commit tab's diff and the editor tab). (First built with the list as the lens, the shown
  file losing its diff when the list went back to Files; Dominik asked for it to stay a diff.) A diff tab's name is
  in the accent color with ± after it. The diff: added lines washed green, removed lines drawn on red where they
  were, between the lines, syntax-colored, not selectable (they aren't in the file); the gutter is washed too.
  The header's path row adds the file's `+N −M` (No changes when it has none: it shows whole), Previous / Next
  Change, which go from the change last shown if it's still in view, else from the middle of the view, and wrap,
  Show Whole File / Fold Unchanged Lines, and Open File (the file's tab, the lines in view kept in view). While a
  file's text is read again (it changed, its tab came back) its last diff stays until the new one is worked out. A
  deleted file shows a note.
- **Unchanged lines fold**, as on GitHub (Dominik asked for it, folded by default, the whole file a click away):
  each change shows with 3 lines either side (git's context), and a code comment's lines; gaps under 4 lines show.
  Each fold is a bar ("N unchanged lines"): clicking it shows its lines; in the gutter, a fold over 20 lines has ↓
  and ↑ showing 20 more under the lines before it or over the lines after it (GitHub's step), a shorter one a single
  arrow for all. Lines shown stay shown for the tab. Show Whole File in the header shows every line in every diff
  tab, for the app's run. The code view holds only the shown lines (`FoldedText`), so a long file with a few
  changes lays out a short text; everything else (line numbers, comments, Attach as Context, copying, reveals,
  Previous / Next) stays in the file's lines, and copying across a fold copies its lines too.
- **Where the lines come from:** git: `git diff -U0` of the file (`:(literal)` pathspec), each hunk's `-` lines
  before its new lines; an untracked or added file is all new. The Session: each successful `Edit` is found
  where its `new_string` is in the file now (every place for Replace All) and diffed as whole lines (the
  snippet widened to the lines it sits in, so a changed word shows its whole old line); a `Write` makes every
  line new (its earlier content isn't in the transcript); an edit not found any more is counted and noted
  (ⓘ in the header). In a file with CRLF line breaks an edit's line breaks are looked for as CRLF too. `FileChanges.numbered` (ADR 0071's line numbers) is gone.
- **The entry points stay:** the environment card's Changes row and an edit step's "Show diff" open the Files
  panel on the Session list (that file, at its first change). The default Layout's overlay `trailing` slot is
  removed; `DiffView` and `DiffTable` are gone. The `diffView` component stays registered, drawing nothing, so a
  Layout file that names it shows no placeholder over the transcript.
- **The tree's filter is removed** (ADR 0112's filter field); `FuzzyMatch` stayed in the `Files` module, unused,
  for when it comes back. Changed since: deleted 2026-12-28, still unused; git has it.

## Why

Reading a change in the file, where it sits, beats a snippet in a sheet; one viewer for files and diffs means
comments, Attach as Context, find and the path bar work on changed files too. git's view is what an editor's
changes list shows (JetBrains' Local Changes, VS Code's Source Control), including unversioned files, which can
be many (a cache folder) but must stay reachable: folded with a count, made only when opened. Removed lines drawn
between the text's lines (room made by the layout manager's delegate, drawn while the text is) cost nothing for
lines off screen; a separate unified-diff text would have broken line numbers, comments and Attach as Context.
A diff tab of its own (not a lens on whatever tab shows) lets a file's diff and the file itself be open side by side
and keeps what a tab shows from changing under you. Folding by leaving lines out of the text (a map between the shown
and the file's lines) rather than hiding them in the layout keeps a huge file with a small change cheap, and the map
is kept at the view's edge, so the rest of the view works in the file's lines as before.

## Consequences

- Room under a line for comment cards now comes from the layout manager's delegate too, not paragraph spacing:
  a card under a last line without a line break gets its room (it didn't before).
- The cell's name is no longer the outline cell's `textField` (the table reset its attributes); typing a name
  still selects its row through the delegate.
- A selection across removed lines isn't filled over them (the layout manager clips them out of its fill).
- Files outside the Session's folder aren't watched: their tab and diff update when something in the folder
  changes or the tab is opened again.
- A comment's code (`CodeCommentText.lines`) and Attach as Context take the file's text, not the shown one, so a
  selection across a fold sends its lines too. Find (⌘F) in a folded diff tab finds only the shown lines.
- Not done: comparing against another base (the desktop app's `main → working tree`), staging or reverting,
  keyboard shortcuts for the switch and for Previous / Next Change, the old line numbers of removed lines.
