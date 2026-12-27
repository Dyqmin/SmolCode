---
number: 0089
title: The design system is data with switchable presets; the default is monochrome with Geist in chrome and the system font in replies
status: accepted
date: 2026-12-01
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
**Changed since** (noted 2026-12-28): the default preset is JetBrains Islands (ADR 0186), and monospaced chrome text is JetBrains Mono (ADR 0120).

## Decision

Supersedes ADR 0065 (palette and amber accent). Part of the UI redesign after the "Claude Code UI — minimal"
design (ADRs 0089–0096), taken as direction expressed through native components, not pixels.

- **Presets.** A theme preset is a JSON file holding only the `Theme` tokens it changes:
  `{"name": "…", "theme": {…}}`. Bundled presets are `Layouts/Resources/Themes/theme-<id>.json` (Default,
  Geist replies, Classic); the user's are `<Application Support>/SmolCode/Themes/*.json`, hot-reloaded like
  Layouts. Settings › Theme picks one (`ThemeStore`, UserDefaults key `themePreset`); the surface style (Ink or
  System) still applies on top. Switching rebuilds the views.
- **Fonts are tokens** (`Theme.fonts`, `FontTokens`): `chrome`, `chromeMono`, `reply`, `replyMono`, each a
  family name, `system` or `system-mono`. Views use `Font.ui` / `uiMono` for chrome and `Font.reply` /
  `replyMono` (and `ReplyTextStyle.font`) for transcript text, never `.system(…)`. An unknown family falls
  back to the system font. Geist and Geist Mono (SIL OFL 1.1) are bundled and registered for the process.
- **Default preset:** chrome in Geist and Geist Mono; **replies keep the system font** and every size and
  spacing tuned in ADRs 0040, 0084, 0085 and 0087 (the "Geist replies" preset switches them to Geist to try it).
- **Palette (ink):** near-black window `#0B0B0D` with the sidebar on it, a content panel `#131315`, raised
  `#18181B`, tiles `#1F1F22`; body `#D4D4D8`, headings `#FAFAFA`. The accent is near-white `#F4F4F5`
  (near-black `#18181B` in light appearance), with `onAccent` for text on it. Attention: needs you `#FBBF24`,
  working `#A1A1AA`, done `#4ADE80`. Diff counts `added`/`removed`. Links stay blue (ADR 0066).
- **Radii:** `large` 22 (popovers, raised panels), new `panel` 28 (content panel, composer). Controls: `bar`
  32 (round header buttons), `composerSend` 34.
- `Theme.current` (and `Palette.current`) mirror the theme in use for code outside the environment.

## Why

Dominik chose the design's monochrome look and Geist, but asked to keep the reply typography that was just
tuned, and to make the design system easy to switch so the design's choices can be tried later.

## Consequences

- The Classic preset brings back the amber accent and system fonts (the old layout is not restored).
- `DesignTokenTests` also checks `.ui(size:)` and friends for raw sizes.
- The app bundle grows by about 650 KB of fonts.
