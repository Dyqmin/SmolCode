---
number: 0071
title: The diff view draws every line lazily, numbers lines from the file on disk, and takes comments that go with the next message
status: superseded by 0073
date: 2026-11-29
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/read-model.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

**Performance.** The diff view is one flat list of rows (file header, diff line, comment, editor, "Show
all"), drawn by a single `LazyVStack`, so only the rows on screen exist. Edits are no longer nested
non-lazy stacks of lines. Syntax highlighting runs per edit, off the main thread, the first time one of
its rows appears. Files can be folded from their header. A `Write` longer than 300 lines still shows its
first 300 lines and a "Show all" button.

**Line numbers.** When the changes load, the app reads each changed file's current content (the user's
project file, never anything in `~/.claude`) and finds where each edit's `new_string` sits. If it's there
(the first match), the edit's lines get two columns like the desktop app: old numbers on removed and
context lines, new numbers on added and context lines. Both columns start at the match's line, because
the text before the snippet was unchanged when the edit ran. A `Write` is numbered from 1. If the file
no longer contains the snippet (a later edit changed it, or the file is gone), that edit has no numbers.

**Comments.** Clicking a line (or the `+` that shows when the pointer is over it) opens an editor under
that line: "Tell Claude what to change". Return adds the comment, Shift-Return starts a new line, and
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

## Replaces / alternatives considered

- **The git working tree diff, like the desktop app** (`main → working tree`): it has exact line numbers
  and collapses unmodified runs, but it needs a `git` process for viewing, and it mixes in changes the
  Session didn't make (the desktop reply in the probe Session had to explain exactly that). Kept the
  Session's own edits from the JSONL (ADR 0002); this can be revisited as a separate "working tree" mode.
- **An `NSTableView`:** faster still for 100k lines, but loses SwiftUI text, the wash cards and the shared
  spring. The lazy stack keeps memory flat for the sizes seen in practice.
- **Comments sent right away:** the desktop app collects them, which lets the user review several places
  and add a message. Kept that.
