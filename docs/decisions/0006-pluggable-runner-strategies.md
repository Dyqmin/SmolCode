---
number: 0006
title: Pluggable Runner strategies with Capabilities, chosen per Session
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/runners.md, docs/architecture/overview.md, docs/product/requirements.md]
---
**Changed since** (noted 2026-12-28): headless is the default Strategy, not the terminal (ADR 0027).

## Decision

A Session is run by a Runner implementing `SessionRunner` (module Runners). Each Strategy declares its
Capabilities (`streamingDeltas`, `nativeApprovals`, `nativeComposer`, `embeddedTerminal`) as an OptionSet.
The UI adapts to Capabilities, never to the concrete Strategy type.

The user picks a Strategy per Session. Switching happens between turns, since every Strategy resumes the
same Session ID. Defaults: embedded terminal for subscription users (Milestone 1), headless for API-key users
(Milestone 2). Strategies live in a registry so new ones are added without touching the UI.

## Why

- Interactive and headless modes have different trade-offs (billing, native approvals, TUI-only commands).
- Capability-driven UI avoids `if strategy is X` branches and lets future strategies slot in.

## Replaces / alternatives considered

- **One fixed strategy**: rejected; neither covers all users and commands.
- **Global setting instead of per Session**: rejected; the right choice depends on the task.
