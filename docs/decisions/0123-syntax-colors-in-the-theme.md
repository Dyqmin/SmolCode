---
number: 0123
title: Code colors are a theme token (palette.syntax), with a JetBrains Islands preset
status: accepted
date: 2026-12-07
decided-by: Claude, accepted by "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/layouts.md]
---
## Decision

Amends ADR 0111 (system colors only). `Palette` gains `syntax`: a map from highlight role (`keyword`, `string`,
`string.special`, … the names in `Rust/GialloFFI/src/roles.rs`) to a hex color. It's an ink color like the
shades and text levels: on the system surface code keeps the system colors. A role the map lacks takes its parent's
color (`string.special` → `string`), then the system color it had before. The default preset sets none, so nothing
changes for it.

`Theme.current` copies the map into `SyntaxColors` (Layouts, behind a `Mutex`), because code is highlighted off
the main actor (`MarkdownBlocks.parse`, the diff table). `SyntaxPalette`'s colors are dynamic `NSColor`s that read
it when drawn, so code highlighted and cached before a theme switch takes the new colors.

A new bundled preset, **JetBrains Islands** (`theme-jetbrains-islands.json`), dark and light: the colors of the
Zed port of the IDE theme (artemevsevev/zed-theme-jetbrains, Apache 2.0), mapped onto our tokens: the IDE's frame
and title bar as window and sidebar, its editor as the content panel, its blue as the accent, its token colors as
`syntax`.

## Why

Dominik asked for a JetBrains Islands theme that covers the app and the code view; with system-only code colors a
preset could restyle everything but the code.

## Replaces / alternatives considered

- **Colors in the role theme (Rust side):** giallo would paint real colors, but spans are cached as role names and
  the highlighter would need a rebuild per theme; the role map in Swift is the seam that already exists.
- **Static colors resolved at highlight time:** cached transcript rows would keep the old theme's code colors.
