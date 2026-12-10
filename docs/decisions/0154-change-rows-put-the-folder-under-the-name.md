---
number: 0154
title: A changed file's row in the Session and Git lists puts its folder on a second line under the name, the row as tall as its two lines
status: accepted
date: 2026-12-10
decided-by: "@Dyqmin"
affects: [docs/product/visual-design.md]
---
## Decision

Amends ADR 0145's row: Dominik found long folders wrapping past the 24 pt row and overlapping the next one, and
asked for the folder under the name and the row's height to fit.

- **A change row** (Session and Git lists): the icon, the file name on the first line, its folder (tertiary, a step
  smaller, cut in the middle) on a second line under it; the icon and `+X −Y` stay beside the name. Each line is a
  single line, cut, never wrapped.
- **Height:** a row with a folder is as tall as its two lines at the theme's `type.ui` plus 4 pt above and below
  (never under 24 pt), worked out again when the text size changes. A file at the folder's top level, the tree's
  rows and the Unversioned Files row keep 24 pt.

## Why

Name and folder were one attributed string in one label; its line breaking wrapped it, and the fixed row height
let the second line spill into the next row. A second line gives the folder room instead of cutting it at the
name's end.
