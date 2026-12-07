---
number: 0126
title: The code views have their own appearance, inheriting the app's by default
status: accepted
date: 2026-12-07
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

Extends ADR 0125. Settings › **Code appearance**: **Inherit** (default, `codeAppearance = inherit`), Dark, Light or
Match system, for the same views as the code theme (the Files panel and Find in Files).

- The code theme is resolved in the code tone. A code theme exists when either setting differs from the app's: a
  code preset, or only a different tone (then the app's preset in that tone).
- The subtree gets the tone's `colorScheme` (SwiftUI) and the AppKit views in it (`CodeTextView`, the file tree) the
  matching `NSAppearance`, so system colors and code colors resolve in it, not the window's.
- Match system for code works while the app's appearance is forced: `SystemAppearance` reads the system's
  `AppleInterfaceStyle` then, and refreshes on `AppleInterfaceThemeChangedNotification`.

## Why

Dominik wanted, for example, a light code view in a dark app, which the code theme alone (always the app's tone)
couldn't give.

## Replaces / alternatives considered

- **A tone inside the code theme picker** (JetBrains Islands Light, …): doubles every entry and doesn't cover Match
  system.
