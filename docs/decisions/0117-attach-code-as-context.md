---
number: 0117
title: Attach as Context from the Files panel, sent as an Excerpt with its file and line
status: accepted
date: 2026-12-05
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/architecture/read-model.md, docs/architecture/files.md, docs/architecture/cli-facts.md]
---
## Decision

Like the desktop app's "Attach as context", selected code in the Files panel's viewer can go with the next
message as a quote that names where it came from:

- **Starting:** right-click a selection ▸ **Attach as Context**, first in the menu, before Add Comment. The selected
  text waits as a chip above the composer (file:line, the text, ×; a click opens the line). It needs a message,
  like a Quote.
- **Format:** the desktop app's, seen in a transcript: the Excerpt marker with a source,
  `<!-- attach: /abs/path/file.py:L17 -->`, then the text as `> ` lines and the message. A range is written
  `:L16-L18` (not seen yet; `:L16-18` is read too). Several go in order after any reply quotes.
- **Reading:** `PromptQuotes` reads the source (`PromptQuotes.Location`); the Excerpt card above the bubble shows
  file:line after "Excerpt" and opens the line when the file is in the Session's folder. Titles, search and
  history lose it like other quotes; `v17-attached-excerpts` re-reads Sessions that already have one.

## Why

The desktop app writes this already (SmolCode showed its marker as raw text), and quoting the exact code with its
place is a natural pair to Code comments: a comment says something about lines; an excerpt hands them over.

## Replaces / alternatives considered

- **The whole lines instead of the selection:** the desktop sample was a whole line either way; the selection is
  what the user chose.
- **A popover on selection:** the right-click menu, as for Quote and Add Comment (ADRs 0110, 0116).
