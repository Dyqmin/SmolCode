---
number: 0115
title: Sent code comments drawn as cards in the prompt bubble, and left out of titles and prompt search
status: accepted
date: 2026-12-05
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md, docs/product/visual-design.md, docs/architecture/files.md]
---
## Decision

Supersedes ADR 0114's "Reading" (sent comments shown as their text). A prompt that starts with code comments in
the desktop app's format (after any quotes) is read apart:

- **Parsing** (`PromptComments`, ReadModel): ``In `path` at line N:``, a fenced block (its tag, the code), then the
  note up to the first blank line; blank lines between comments; the rest is the message. Anything that doesn't
  match exactly stays the prompt's text. The writer is the same type, and notes are written without blank lines,
  so what the app sends reads back exactly.
- **Drawing:** each comment is a card in the bubble, under any quotes and above the message: file:line, the code
  (secondary monospace, up to 3 lines), the note. Clicking it opens the file at the line in the Files panel.
- **Titles, prompt search and history** use the message; when a prompt is only comments, their notes. Migration
  `v16-prompt-comments` re-reads Sessions with a stored prompt that starts with a comment.

## Why

A prompt of Markdown headers and code fences reads poorly in a bubble and as a Session's title; the comments are
the context, the message (or the notes) is what the user said. Sessions commented in the desktop app show the same.

## Replaces / alternatives considered

- **Keeping them as text** (ADR 0114): readable to the model, noisy to the user.
- **Notes with blank lines:** a note would end ambiguously before the message; the app drops blank lines from notes
  instead.
