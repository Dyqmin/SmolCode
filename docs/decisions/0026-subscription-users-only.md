---
number: 0026
title: Target subscription users only
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/product/vision.md, docs/architecture/runners.md, docs/product/requirements.md, docs/product/roadmap.md]
---
**Changed since** (noted 2026-12-28): headless is the default Strategy, not the terminal (ADR 0027).

## Decision

The app targets users on a Claude subscription (logged in via OAuth), and only them. API-key users (and
Bedrock, Vertex or Foundry setups) are out of scope: no special defaults, no API-key flows, and no testing for
them.

This amends the "headless is the default for API-key users" statements in ADR 0006 and ADR 0008. The rest of
those ADRs stands. Strategy defaults are set by ADR 0023: terminal by default, headless opt-in.

## Why

Focus. Subscription users are the audience that has the desktop app's process-per-session problem, and one
billing model keeps Strategy defaults, notices and testing simple.

## Replaces / alternatives considered

- **Support both subscription and API-key users (the original plan)**: deferred. Nothing in the architecture
  prevents adding API-key users later; Strategies are already a registry, chosen per Session.
