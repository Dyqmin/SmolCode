---
number: 0125
title: A code theme for the Files panel and Find in Files, inheriting the app's theme by default
status: accepted
date: 2026-12-07
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

Settings › **Code theme** picks a theme preset for the code views: the Files panel (code view, path bar, file tree)
and the Find in Files dialog. **Inherit** (the default, `codeThemePreset = inherit`) uses the app's theme, so nothing
changes until another preset is chosen.

- The code theme is the chosen preset resolved in the Appearance's tone (ADR 0124). The root hands it down as
  `codeTheme` in the environment (nil while it inherits) and keeps it in `Theme.code`; `codeThemed()` makes it the
  `theme` of those views, with its text levels and accent, so the content panel, the tree and the sheet take its
  colors. Fonts and sizes stay the app theme's (they're read from `Theme.current`).
- Code colors get a second table: `SyntaxColors` keeps the code theme's `palette.syntax` apart from the app's, and
  `SyntaxPalette` has dynamic colors per `SyntaxScope` (`app` for replies and diffs, `code` for `CodeTextView` and
  Find in Files rows); `code` falls back to the app's while it inherits.
- The code view's own text is the theme's reply `body` color in ink (an editor's foreground), and its line numbers
  take the code theme's tertiary text.

## Why

Dominik asked to theme code separately from the app, e.g. JetBrains Islands for files with the default theme
around, with Inherit as the default.

## Replaces / alternatives considered

- **Code colors only (`syntax`):** a dark editor palette's token colors on another theme's panel would clash; the
  whole palette goes with it.
- **Diffs and replies' code blocks too:** they sit inside the transcript, in the app's theme; left out.
