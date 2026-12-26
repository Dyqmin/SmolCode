---
number: 0215
title: Codex gets App tools as dynamic tools, fixed when its thread starts; first the Next step card
status: accepted
date: 2026-12-26
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/runners.md, docs/architecture/read-model.md, docs/architecture/codex-facts.md, docs/product/roadmap.md, docs/product/glossary.md]
---
## Decision

Builds on ADRs 0142 and 0213. A Codex Session gets App tools from the same `AppToolRegistry` as Claude Code's. The first one is `wrap_up`,
with the same description and the same answers, so the Next step card, its answers and the sidebar's status work as they do for Claude.

- **Carried as `dynamicTools`** in `thread/start`, called through `item/tool/call`; no MCP server. A server of the registry becomes a
  namespace of the same name (`<app>_turn`), and a call is read as `mcp__<namespace>__<tool>`, the name it has with Claude Code. So
  everything that looks for a tool by name finds both.
- **A thread keeps the tools it started with.** Codex stores them in the thread's file and takes no new ones on a resume. So:
  - a Codex Session from before this, or started outside the app, has none;
  - a description or tool changed by an app update reaches only new Sessions;
  - with "End turns with a Next step card" switched off, an older Session still calls `wrap_up`. The call is refused with "the user turned this
    tool off", no card shows, and the agent asks in its text. Its recap isn't the Session's status either.
- **Subagents have the thread's tools too.** Their calls are refused: the card is about the Session.
- **Only `automatic` tools are offered.** Codex asks nobody before it calls one, so a tool that needs the user's yes would need a card first.
- **A call may stay open.** When the turn is stopped or Codex ends, its handler is cancelled.

The nested Session tools are in ADR 0216. `get_status` isn't offered yet (roadmap).

## Alternatives considered

- **An MCP server for Codex**, given in its config at each start: its tools could change on a resume, but it needs a process or a port, which ADR
  0142 turned down, and each call would ask for approval in Manual.
- **Leaving the switched-off tool working** in older Sessions: the switch would seem broken.
