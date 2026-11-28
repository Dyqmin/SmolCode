---
number: 0063
title: Alerts and Pickers over the transcript are opaque raised panels in Ink, with a visible edge and dismiss button
status: proposed
date: 2026-11-28
decided-by: Claude (requested by @Dyqmin)
affects: [docs/product/visual-design.md]
---
## Decision

A fourth surface, **Raised** (`raisedPanel(theme)`), for chrome that floats *over* the transcript and must
read at a glance: the error banner, the left-behind banner, the composer's failure note, the command Picker,
prompt history and the Rewind undo pill.

- **Ink:** opaque fill `white 11.5 %` (a visible step above the black window), a 1 pt edge at white 13 %,
  and a soft shadow (black 55 %, radius 18, y 8). Like shadcn's toast on a black page, in native controls.
- **System:** unchanged, regular Liquid Glass.
- The ×: `DismissButton`, a 22 pt circle with a faint fill, instead of a bare secondary-gray glyph.
- Ink's regular floating glass (composer, cards) keeps its glass, with the edge raised from 0.5 pt (16 → 4 %)
  to 1 pt (18 → 8 %).

## Why

@Dyqmin: the alerts were barely visible on the black window, the × was hard to see, the edge too thin, and
the slash-command Picker's text was unreadable. Glass tinted 75 % black over near-black content is almost
the window's own color, and its translucency blurred the transcript's text into the Picker's rows.

## Replaces / alternatives considered

- **Lighter glass tint:** still translucent; text behind keeps bleeding through a list of small text.
- **Raised everywhere** (composer and cards too): the composer reads fine as glass and stays native.
