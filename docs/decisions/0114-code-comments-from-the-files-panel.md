---
number: 0114
title: Code comments on a line or lines in the Files panel, sent in the desktop app's format and drawn as cards in the prompt
status: accepted
date: 2026-12-05
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/architecture/files.md, docs/architecture/cli-facts.md, docs/architecture/read-model.md]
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
- **Several lines** (2026-12-05, was ADR 0116): right-click in the viewer ▸ **Add Comment** (first in the menu; "Add Comment on Lines 16–18" for a
  selection over several lines). It covers every line the selection touches, whole; without a selection, the clicked line. The gutter's + stays
  for one line. The desktop app's format, seen in a transcript: ``In `path` at lines 16-18:``, the block holding the whole lines. Cards read
  "Lines 16–18" (under the range's last line), chips and sent cards `file:16–18`.
- **Reading** (2026-12-05, was ADR 0115): a sent prompt that starts with code comments (after any quotes) is read apart by `PromptComments`
  (ReadModel), the same type that writes them: the header, the fenced block, the note up to the first blank line; the rest is the message. Anything
  that doesn't match exactly stays the prompt's text. Notes are written without blank lines, so what the app sends reads back exactly.
  - Each comment is a card in the bubble, under any quotes and above the message: file:line, the code (secondary monospace, up to 3 lines), the
    note. Clicking it opens the file at the line in the Files panel.
  - Titles, prompt search and history use the message; when a prompt is only comments, their notes. Migration `v16-prompt-comments` re-reads
    Sessions with a stored prompt that starts with a comment.
- **Cards in the code view:** the line gets paragraph spacing as tall as its cards, and the cards (SwiftUI in
  `NSHostingController`s) lie over that space, so the lines after them move down and line numbers stay right.

## Why

Pointing at a line is the most direct way to talk about code, and the desktop app already sends a plain format
both apps can read (the model reads it as Markdown). Calling it a comment matches the desktop app's "Add comment"
and keeps Quote for replies.

A prompt of Markdown headers and code fences reads poorly in a bubble and as a Session's title: the comments are the context, the message (or the
notes) is what the user said. Sessions commented in the desktop app show the same.

## Replaces / alternatives considered

- **Quote from a selection in the viewer** (the earlier plan, files.md "Not yet"): the desktop app comments on
  lines instead, and its format names the file and line.
- **Comments in a popover:** the desktop app shows them inline, and inline they stay visible while reading on.
- **The desktop app's popover on every selection** ("Attach as context", "Add comment"): we keep selections calm, as for Quote (ADR 0110); the
  right-click menu is a system component and appears only when asked for.
- **Sent comments kept as text:** readable to the model, noisy to the user.
- **Notes with blank lines:** a note would end ambiguously before the message; the app drops blank lines from notes instead.
