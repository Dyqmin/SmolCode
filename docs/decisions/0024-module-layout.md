---
number: 0024
title: Module layout in one local Swift package
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [CLAUDE.md, docs/architecture/overview.md]
---
## Decision

One local Swift package at `Packages/AppNameKit` with nine library modules: AppCore, ReadModel,
SessionIndex, Processes, Runners, CommandSystem, Layouts, AppUI, Diagnostics. The Xcode app target links
only AppUI.

Deviations from the suggested module names:
- `Commands` → **CommandSystem**: `Commands` collides with SwiftUI's `Commands` protocol.
- `Index` → **SessionIndex**: `Index` is ambiguous with collection `Index` types.
- `UI` → **AppUI**: too generic as a module name.
- Added **AppCore** for shared value types (SessionID, AttentionState, StrategyCapabilities, AppIdentity),
  so modules don't depend on each other just for types and cycles are avoided.

## Why

- Module boundaries enforce the seams (e.g. ReadModel can't import Runners).
- A package lets `swift test` run outside Xcode, fast and scriptable.

## Replaces / alternatives considered

- **Frameworks inside the Xcode project**: rejected; more project-file churn, no `swift test`.
- **Single app target with folders**: rejected; no enforced boundaries.
