---
number: 0114
title: Code comments on lines in the Files panel, sent in the desktop app's format
status: accepted
date: 2026-12-05
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/architecture/files.md, docs/architecture/cli-facts.md]
---
## Decision

The Files panel's viewer gets the desktop app's line comments (named **Code comment**, not Quote: it's a note on
a line, not a selection of text):

- **Adding:** hovering a line (its text or its gutter) shows **+** before its number, in the accent colour;
  clicking the gutter opens a card under the line: "Line N", a field, and the add button. Return adds it, Esc
  cancels.
- **Waiting:** an added comment stays under its line ("Line N · Added to prompt"; edit and remove on hover) and as
  a chip above the composer (file:line, the note, ×; clicking it opens the file at the line). Comments belong to
  the Session, like Quotes, and go with the next message.
- **Sending:** the desktop app's text (cli-facts, "Code comments in prompts"): ``In `path` at line N:``, the line
  in a fenced block tagged by language, the note; blocks separated by a blank line; the message, if any, after
  them. Send works with comments and no message: the prompt is just the comments.
- **Reading:** a sent prompt shows as its text for now; no parsing into cards.
- **Cards in the code view:** the line gets paragraph spacing as tall as its cards, and the cards (SwiftUI in
  `NSHostingController`s) lie over that space, so the lines after them move down and line numbers stay right.

## Why

Pointing at a line is the most direct way to talk about code, and the desktop app already sends a plain format
both apps can read (the model reads it as Markdown). Calling it a comment matches the desktop app's "Add comment"
and keeps Quote for replies.

## Replaces / alternatives considered

- **Quote from a selection in the viewer** (the earlier plan, files.md "Not yet"): the desktop app comments on
  lines instead, and its format names the file and line.
- **Comments in a popover:** the desktop app shows them inline, and inline they stay visible while reading on.
- **Ranges of lines:** not added until the desktop app's format for them is seen.
