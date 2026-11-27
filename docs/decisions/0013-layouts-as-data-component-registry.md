---
number: 0013
title: Layouts as data and a Component registry from day one
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/layouts.md, docs/product/vision.md, docs/product/roadmap.md]
---
## Decision

- A Component registry (module Layouts) of native building blocks: session list, transcript, terminal,
  composer, Catch-up card, context meter, diff view, etc.
- The default UI is itself a Layout file (JSON) built from the registry, not a hard-coded SwiftUI hierarchy.
  Layout files hot-reload via FSEvents on the config folder.
- Theme tokens (colors, spacing, the motion spring) live in the theme, shared by all Layouts.
- Seams only, nothing built: JavaScriptCore behaviour mods with a capability manifest, an optional shared
  lazily created WKWebView panel, and an agent contract (AGENTS.md, JSON Schema for Layouts, `.d.ts`, a
  `check` command, control socket + CLI).

## Why

Avoid rewrites: anything expected to become extensible is a registry or data from the start, even with only
built-ins.

## Replaces / alternatives considered

- **Hard-coded SwiftUI hierarchy, extract later**: rejected; extraction later means a rewrite.
- **Web-based layouts**: rejected; conflicts with memory and native feel.
