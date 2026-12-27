---
number: 0113
title: Files panel header across the panel, the path as segments listing their folder, and a tree that hides
status: accepted
date: 2026-12-05
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md, docs/architecture/files.md]
---
**Changed since** (noted 2026-12-28): the header is laid out as in ADR 0190.

## Decision

Amends ADR 0112's "Inside the panel", from Dominik's testing, to match the desktop app:

- **Layout:** a header across the whole panel (the open files' tabs; the shown file's path as segments, with its
  ⋯ actions), a hairline, then the two columns: the viewer and the tree. The tree's toggle (`sidebar.right`) and the
  panel's close button sit at the tabs' trailing end; whether the tree shows is remembered (`filesTreeShown`).
- **Tabs:** smaller (26 pt high), no room set aside for ×: hovering a tab shows × over the end of its name, the name
  fading out under it; hovering × gives it a circle.
- **Path segments:** each opens a list of its folder (the file's own segment, the folder it's in) as a small tree:
  the folders down to the shown file start open and the file is marked; choosing a file opens it.
- **The tree's selection is what was chosen in the tree:** selecting a tab no longer selects or scrolls to the file
  in the tree.
- **Tree rows:** the icon's glyph is centred on the disclosure chevron and the name, and is the same size at every
  depth (the cell no longer hands its icon to the source list, which sized top-level icons larger).

## Why

- The tabs and path belong to the whole panel, not the viewer's column; the desktop app puts them there, and the
  tree can then hide to give the code the width.
- Following the tab in the tree moved the tree under the user's hand (they lost their place in it).
- Segments that list their folder let the user move to a nearby file without the tree.

## Replaces / alternatives considered

- **A native `NSMenu` for the segments:** submenus open sideways and can't show the path to the current file open
  in place; the desktop app shows a small tree.
