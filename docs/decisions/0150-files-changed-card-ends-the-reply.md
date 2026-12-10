---
number: 0150
title: A reply that changed files ends with a card listing them, each opening its changes
status: accepted
date: 2026-12-10
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/read-model.md, docs/product/visual-design.md]
---
## Decision

The last row of a reply group (the row with the reply's action bar) shows a **Files changed** card when the
turn's Edit, MultiEdit or Write calls changed files: one line per file, in the order first changed, with the
file name and the lines added and removed (failed calls left out). A click opens that file's changes in the
Files panel (`showChanges(focus:)`, as a step's changed file does). The transcript's last reply gets it once
its turn is over, not while it runs.

It's not a row of its own: it's computed for the row (`TranscriptModel.turnChanges(for:)`) from the steps
already in the outline, decoding only their call lines, and cached per generation.

## Why

The desktop app ends such a reply with this card, and it's the quickest way back to what a turn did: the edits
are otherwise folded into step groups ("Ran 4 commands, edited a file").

## Alternatives considered

- **A synthetic row after the reply:** a row needs a line offset of its own for its identity, and the reply's
  action bar would end up above the card instead of under it.
