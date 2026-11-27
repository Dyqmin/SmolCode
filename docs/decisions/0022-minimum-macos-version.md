---
number: 0022
title: Minimum macOS version is macOS 26
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/product/principles.md, docs/architecture/layouts.md, docs/product/roadmap.md, CLAUDE.md]
---
## Decision

The minimum supported version is **macOS 26**. The app target's deployment target and the package platform
are both 26.0.

- Liquid Glass is used natively: `glassEffect`, `GlassEffectContainer`, and `glassEffectID` for morphing
  (the Picker growing from the composer, `/rev` becoming a Chip, the transcript/terminal surface).
- APIs newer than 26 (the SDK on the dev machine is 27.0) need `if #available` checks.

## Why

- "Morph, don't pop" (ADR 0018) is much cheaper with `glassEffectID` than with morphing done by hand.
- Native glass matches the system chrome, which serves "native and calm".
- The target audience (developers running Claude Code on recent Macs) is on current macOS.

## Replaces / alternatives considered

- **macOS 15**: rejected. It would mean materials instead of glass and hand-built morphing, for a small
  audience gain.
- **macOS 27 (Xcode template default)**: rejected. It would exclude users still on 26.
