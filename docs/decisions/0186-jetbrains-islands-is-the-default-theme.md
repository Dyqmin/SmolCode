---
number: 0186
title: JetBrains Islands is the default theme, and the old default is called Stone
status: accepted
date: 2026-12-22
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

- **JetBrains Islands is the default preset** (`ThemeStore.defaultPresetID`). `Theme.default` is that preset, so views
  without a chosen theme, and every test that doesn't name one, use it too. A theme picked in Settings stays.
- **The old default is named Stone.** Its id stays `default`, so a saved choice keeps working.
- **Presets still build on the old default's tokens,** now `Theme.base`: files that name only some tokens, the user's
  included, look as before. Amends ADRs 0089 and 0098.

## Why

Dominik asked for it: JetBrains Islands is the theme to design and test in, and the one a new install should show. A theme
named "Default" that isn't the default would mislead.

## Alternatives considered

- **JetBrains Islands' colors as the base tokens:** it would recolor Classic, Geist replies, macOS and the user's own files.
- **Renaming the id too:** needs a migration of the saved setting for nothing the user sees.
