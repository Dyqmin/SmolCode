---
number: 0116
title: Code comments on a range of lines, from the code view's right-click menu
status: accepted
date: 2026-12-05
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/architecture/files.md, docs/architecture/cli-facts.md]
---
## Decision

Supersedes ADR 0114's "Ranges of lines: not added until seen". A code comment can cover several lines:

- **Starting one:** right-click in the Files panel's viewer ▸ **Add Comment** (first in the menu; "Add Comment
  on Lines 16–18" for a selection over several lines). It covers every line the selection touches, whole; without
  a selection, the clicked line. The gutter's + stays for one line.
- **Format:** the desktop app's, seen in a transcript: ``In `path` at lines 16-18:``, the block holding the whole
  lines. One line stays ``at line N``. `PromptComments` reads both.
- **Showing:** "Lines 16–18" on the cards (under the range's last line), `file:16–18` on chips and sent cards.

## Why

Comments are often about a few lines together; the desktop app supports it and its format is now known.

## Replaces / alternatives considered

- **The desktop app's popover on every selection** ("Attach as context", "Add comment"): we keep selections calm,
  as for Quote (ADR 0110); the right-click menu is a system component and appears only when asked for.
- **"Attach as context":** left out until its format is seen.
