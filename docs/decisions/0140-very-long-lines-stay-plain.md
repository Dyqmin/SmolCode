---
number: 0140
title: Lines over 10,000 characters are not highlighted, and their files don't wrap
status: accepted
date: 2026-12-09
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/files.md]
---
## Decision

Amends ADR 0111's highlighting and ADR 0112's viewer, for lines longer than `Highlighter.maxLineLength`
(10,000 UTF-16 units, without the line break):

- **Not highlighted.** `Highlighter` takes such a line's content out before giallo runs (the line break stays, so
  it's an empty line to the tokenizer) and moves the spans after it back to their places; a span across a cut line
  is dropped. The other lines highlight as before. In `Highlighter`, so the Files panel, Find in Files and code
  blocks all get it.
- **No wrapping in that file.** `CodeTextView` doesn't wrap a file with such a line: each line is one line, with a
  horizontal scroller. Code comment cards then take the visible width. Other files wrap as before.

## Why

Dominik opened a 263 KB minified JavaScript file, all on one line, and the app froze. TextKit 1 lays a paragraph
out whole (non-contiguous layout skips paragraphs, not parts of one), so the line was laid out in full every time:

- Coloured (46,480 spans) it was ~1.5 s for each layout; a width change and the panel's first layouts each paid it.
  By line length, a width change plus the first screen: 5,000 characters 9 ms, 10,000 17 ms, 20,000 37 ms, 40,000
  84 ms, 80,000 213 ms. VS Code stops tokenizing lines at 20,000 characters for the same reason.
- Plain but wrapped, still ~320 ms for each width change (the text view finds its height by laying the whole line
  out again), and 1.3 s to open. Unwrapped: 1 ms for a width change, ~0.7 s to open (Debug), once.
- The tokenizer is slow on such lines too: 883 ms for this file, and ~n² on a long line of spaces (blanking the
  line instead of taking it out never finished). Taken out, 19 ms.

Not taken: switching the viewer to TextKit 2 (a rewrite of the viewer, its ruler and the cards).
