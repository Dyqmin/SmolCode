---
number: 0001
title: Native Swift app wrapping the real claude CLI
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/vision.md, docs/architecture/overview.md, CLAUDE.md]
---
**Changed since** (noted 2026-12-28): Codex is a second harness (ADR 0213), so not every Session is run by `claude`.

## Decision

AppName is a native macOS app written in Swift (SwiftUI for chrome, AppKit where performance or control
requires it). It does not reimplement the agent: every Session is run by the real `claude` CLI installed on
the machine, and the app only reads what the CLI writes and sends intents to the CLI process.

## Why

- The official desktop app keeps a `claude` process (100–250 MB) alive per Session, even just to view it.
  A native client can view everything with zero processes and stay small.
- Wrapping the CLI keeps behaviour, auth, tools, hooks, skills, plugins and MCP exactly as the user has them
  configured. We inherit improvements to the CLI for free.
- Native components give the calm, system-consistent feel the product principles ask for.

## Replaces / alternatives considered

- **Electron / web UI**: rejected; memory cost is the problem we are solving.
- **Reimplementing the agent on the Anthropic API / Agent SDK**: rejected; diverges from the user's real
  Claude Code setup and duplicates a fast-moving product.
- **Forking the official desktop app**: not possible and would inherit its process model.
