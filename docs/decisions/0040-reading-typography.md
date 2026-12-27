---
number: 0040
title: Transcript typography sized for reading, like the desktop app
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
**Changed since** (noted 2026-12-28): the readable column is 728 pt (ADR 0087), and inline code is 0.9 of its text's size (ADR 0084).

## Decision

The transcript uses a `Typography` theme token (`Theme.type`) instead of the macOS text styles:

| Token | Default | Used for |
|---|---|---|
| `prose` | 15 pt | Agent prose, prompts, lists, quotes (headings: +3 pt for h1–h2, prose size for h3+, semibold) |
| `proseLineSpacing` | +6 pt | Between wrapped lines of prose (≈1.5 line height) |
| `blockSpacing` | 14 pt | Between blocks of one reply |
| `secondary` | 14 pt | Step group lines, expanded steps, thinking, compact summaries |
| `code` | 13 pt | Code blocks; commands and tool results use `code − 1`. Inline code is monospaced at the surrounding size |

Rows are 8 pt apart on each side; a new prompt starts 28 pt below the previous turn. The readable column
narrows from 720 to 680 pt, so lines stay around 80–90 characters at the larger size. The token is decoded
leniently, like the rest of `Theme`.

## Why

Side by side with the official desktop app, our transcript read as dense: `.body` (13 pt) with +3 line
spacing, 8 pt between blocks, tool rows in `.callout`. The desktop app sets prose at about 15 pt with
roughly 1.5 line height, more air between blocks, and step group lines nearly as large as prose, in a
secondary color. macOS has no Dynamic Type scaling for these styles, so the "Dynamic Type sizes only" rule
from ADR 0033 (proposed) bought nothing here.

## Consequences

- Tokens, not literals: a theme (and later a mod) can tune reading size without code changes.
- Other surfaces (sidebar, cards, Picker) keep the system text styles.
- Taller rows: the table measures every row with SwiftUI, so nothing else changes.
