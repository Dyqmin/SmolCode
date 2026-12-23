---
number: 0200
title: The composer floats over a maximized Files or Changes tab, as a small bar that grows when clicked
status: proposed
date: 2026-12-23
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/architecture/files.md, docs/product/glossary.md, docs/product/visual-design.md]
---
## Decision

Amends ADR 0195.

- **While the side pane is maximized on Files or Changes, a bar floats at its bottom center**: what's typed so far, or
  "Message Claude" / "Claude is working…" / "Claude is waiting for you", then how many code comments wait, how much else is
  attached, and the mic.
- **Clicking it grows it into the whole composer**: attachments, field, mode, model, context, and an approval that waits. A click
  anywhere else in the window (which still does what it does there), Esc or sending shrinks it back. ⌘. stops the turn, since Esc
  is taken.
- **It's the same message as in the chat.** The text, the Chip and shell mode are in the model (`ComposerDraft`), so they're
  there on both sides of Maximize.
- **Attach as Context opens it** instead of going back to the chat, as ADR 0195 had it.
- **Not over a side chat or a terminal**, which have a field of their own at the bottom; there ADR 0195 holds.
- **The covered composer's shortcuts are off**, so ⌘↩ can't send or approve something nobody sees.

## Why

Reading code and commenting on it ends in a message. Until now that meant leaving the maximized pane, and nothing there
showed that comments were waiting. Antigravity does the same.

## What it costs

- The composer exists twice while it's open.
- The bar covers a little code. The code view scrolls past its end by the bar's height, so the last lines can be read.

## Alternatives considered

- **Moving the one composer** between the chat and the pane: SwiftUI would build it again anyway, and the transcript's end would
  jump as its room went.
- **Always the whole composer:** it hides several lines of what's being read.
- **Shrinking when the field loses the keyboard:** clicks on tabs, buttons and empty space don't take it.
