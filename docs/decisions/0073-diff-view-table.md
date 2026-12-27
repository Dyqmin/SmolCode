---
number: 0073
title: The diff view draws lines in a table with computed heights; comments work as in ADR 0071
status: superseded by 0095
date: 2026-11-29
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

**Performance.** The diff view is one flat list of rows (summary, file header, note, diff line, comment,
editor, "Show all") in an `NSTableView` (`DiffTable`). Diff lines are drawn by a small AppKit view
(`DiffLineCell`): numbers, marker and code, wrapped by character, with heights computed from the monospaced
character width, so no row is laid out to be measured. Only visible cells exist, and they're reused. The
other rows are SwiftUI views in hosting cells, measured once per width. Highlighting runs per edit off the
main thread the first time one of its lines shows (tree-sitter spans there, the attributed strings on the
main thread). Files fold from their header. An edit longer than 300 lines shows its first 300 lines and a
"Show all" button. Lines aren't text-selectable; their context menu has Copy Line and Comment on This Line.

**Line numbers.** When the changes load, the app reads each changed file's current content (the user's
project file, never anything in `~/.claude`) and finds where each edit's `new_string` sits. If it's there
(the first match), the edit's lines get two columns like the desktop app: old numbers on removed and
context lines, new numbers on added and context lines. Both columns start at the match's line, because
the text before the snippet was unchanged when the edit ran. A `Write` is numbered from 1. If the file
no longer contains the snippet (a later edit changed it, or the file is gone), that edit has no numbers.

**Comments.** Clicking a line's numbers (or the `+` that shows over them under the pointer, the context
menu, or VoiceOver's "Comment" action) opens an editor under that line: "Tell Claude what to change". Return adds the comment, Shift-Return starts a new line, and
Escape cancels. The comment stays under its line ("Line 177 · Added to prompt", with remove) and shows
as a card above the composer's text bar, like the shell pills (ADR 0068). The next message carries the
comments in front of its text, in the desktop app's format (seen in a desktop transcript, cli-facts):

````
In `<path relative to the Session folder>` at line <n>:
```<language>
<the line>
```
<comment>
````

Comments are separated by a blank line, and the typed text follows after another blank line. Without a
line number the header is just ``In `<path>`:``. Return on an empty field sends only the comments. They
belong to the Session, and they live only in memory until they are sent.

## Why

@Dyqmin asked for comments on the diff like the desktop app, and pointed out that the view isn't built
for thousands of changed lines: each edit rendered all its lines in a plain `VStack`, so a long `Write`
created thousands of views at once. The desktop app's comments are plain prompt text (checked in a
desktop transcript), so sending them needs nothing from the CLI.

Smoke test on 2026-11-29 (scratch build, a synthetic Session with a 5,000-line `Write` and a 2,000-line
`Edit`, both expanded: about 8,300 rows, swept top to bottom twice): ADR 0071's `LazyVStack` grew from 213 MB
to about 870 MB and kept it, because a lazy stack keeps every row it has built. A SwiftUI `List` measured
every row when the view opened (443 MB at once, scrolling stalled). The table opened at 171 MB and stayed
at 205–207 MB through both sweeps, about 20 ms of CPU per scroll jump.

## Replaces / alternatives considered

- **ADR 0071** decided the same, drawn by a `LazyVStack`; this replaces only how the rows are drawn.

- **The git working tree diff, like the desktop app** (`main → working tree`): it has exact line numbers
  and collapses unmodified runs, but it needs a `git` process for viewing, and it mixes in changes the
  Session didn't make (the desktop reply in the probe Session had to explain exactly that). Kept the
  Session's own edits from the JSONL (ADR 0002); this can be revisited as a separate "working tree" mode.
- **A `LazyVStack` or a SwiftUI `List`:** measured above; neither keeps memory flat.
- **Selectable line text:** SwiftUI text selection per line came with the lazy stack. A table cell that draws
  its text can't offer it cheaply; Copy Line covers the common case.
- **Comments sent right away:** the desktop app collects them, which lets the user review several places
  and add a message. Kept that.
