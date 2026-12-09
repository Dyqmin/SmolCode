---
number: 0139
title: File-type icons from the JetBrains New UI set, and tree rows selected like Session rows
status: accepted
date: 2026-12-09
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/files.md]
---
## Decision

Amends ADR 0112's tree rows, from Dominik:

- **Icons:** the Files panel's tree and the path bar's folder lists show full-colour file-type icons from the
  JetBrains New UI set (via `ankddev/zed-jetbrains-newui-icons`, MIT / Apache-2.0; the icons are JetBrains',
  Apache-2.0), not SF Symbols. They ship as SVGs in AppUI's `Resources/FileIcons` with a `NOTICE.txt`; a type's
  light or `_dark` drawing follows the appearance it's drawn in (the code theme's tone, ADR 0126). `FileIcons` picks
  one by file name (`Makefile`, `Dockerfile`, `go.mod`, `.gitignore`, ESLint configs), then extension; anything
  else gets the set's generic file. Folders use the set's folder.
- **Selection:** a tree row is selected and hovered like a Session row in the sidebar (ADRs 0090, 0097, 0108):
  filled with `palette.selection` at radius `bubble` (lifted to 88% on hover), its name `onSelection` and medium;
  other rows get a 7% text wash on hover. The system's blue source-list highlight is gone, so a coloured icon never
  sits on a blue row.

## Why

Coloured icons tell a TypeScript file from a JSON or a shell script at a glance; with SF Symbols every code file
was the same `</>`. SVGs load as vector images in `NSImage`, so no asset catalog or conversion is needed. The
selection change keeps the icons readable on the chosen row and makes the tree match the sidebar.
