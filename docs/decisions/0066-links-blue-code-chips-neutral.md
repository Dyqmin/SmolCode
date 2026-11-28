---
number: 0066
title: Links in replies are a calm blue, and inline code is a neutral rounded chip, like the desktop app
status: proposed
date: 2026-11-28
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

Amends ADR 0065 for text inside replies (the rest of 0065 stands):

- **Links** aren't amber. In replies and the Catch-up card's file list they're a calm blue, underlined
  (`palette.link` `#7AA8EE` in ink; the system link color in system style).
- **Inline code** is a neutral chip: a shade between text and background (`primary` at 10%), corners of
  3.5 pt, 3 pt of padding each side, text in the body color. No accent tint, and file paths aren't colored
  apart from identifiers (`palette.path` is gone). The chips are drawn by `InlineText`: a `TextRenderer`
  draws a rounded rect under each span marked `InlineCodeChip`, because an AttributedString background
  can't be rounded. A thin space on each side keeps the chip's padding off the neighboring letters.

## Why

@Dyqmin, comparing with the Claude Code desktop app: links don't need the accent, and inline code there is
just a variation between text and background, with tiny rounded corners.

## Replaces / alternatives considered

- **ADR 0065's accent-tinted chips with blue-gray paths:** too much color for text you read.
- **AttributedString `backgroundColor`:** square corners, and the chip touches the letters around it.
