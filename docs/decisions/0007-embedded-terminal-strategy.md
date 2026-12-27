---
number: 0007
title: Embedded terminal Strategy via SwiftTerm, runner-owned view
status: accepted
date: 2026-11-27
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/process-lifecycle.md, docs/architecture/cli-facts.md]
---
**Changed since** (noted 2026-12-28): headless is the default Strategy, not the terminal (ADR 0027).

## Decision

The default Strategy in Milestone 1 runs interactive `claude` (`--resume <id>` for existing Sessions,
`--session-id <uuid>` for new ones so the ID and JSONL path are known before spawn) in a PTY rendered with
SwiftTerm. Capability: `embeddedTerminal`.

- Terminal output is never parsed; the native transcript comes from the JSONL.
- The SwiftTerm view is owned by the Runner. The `NSViewRepresentable` returns the existing instance, so
  scrollback survives view recreation. Transcript ↔ terminal toggling is visibility only. Scrollback is
  capped.
- When the terminal is focused, Ctrl/Esc keys pass through to the TUI; app shortcuts use ⌘.
- Session lock: before spawning, check our lockfile and `~/.claude/sessions/<pid>.json` (pid, sessionId,
  cwd, status) for a live process with that Session ID (see [cli-facts](../architecture/cli-facts.md)).

## Why

- Interactive use is the ordinary subscription path (see ADR 0023 for the open billing question).
- Every built-in command works, so terminal fallback commands (ADR 0014) need no special handling.
- Runner ownership keeps state independent from SwiftUI's view lifecycle.

## Replaces / alternatives considered

- **SwiftUI-owned terminal view**: rejected; scrollback lost on view recreation.
- **External Terminal.app**: rejected; loses integration and lifecycle control.
- **Hidden PTY behind native UI**: rejected, see ADR 0009.
