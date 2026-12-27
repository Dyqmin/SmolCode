---
number: 0021
title: Deferred: queue, worktrees, done-checks, automations
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/product/roadmap.md, docs/product/requirements.md]
---
**Changed since** (noted 2026-12-28): worktrees came with ADR 0060, and the first native config editor, `/mcp`, with ADR 0130.

## Decision

Not built now, listed as "later" in the roadmap: task queue, one-click worktrees, per-repo done-checks,
automations, 24/7 server, multi-agent dispatch, the mod runtime, native config editors (`/mcp`, `/hooks`,
`/agents`, `/permissions`, `/memory`), shortcut mirroring.

## Why

Focus on the core: zero-process viewing, a safe process lifecycle and the attention-first UI. The seams
(registries, Layouts, Capabilities) keep these additive later.

## Replaces / alternatives considered

- **Building them in Milestone 1**: rejected; scope.
