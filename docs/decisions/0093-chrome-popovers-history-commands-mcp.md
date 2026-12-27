---
number: 0093
title: Prompt history, commands and MCP servers open as the design's popovers; in history Return inserts and ⇥ switches scope
status: accepted
date: 2026-12-01
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/commands.md, docs/architecture/runners.md, docs/product/requirements.md, docs/product/visual-design.md]
---
**Changed since** (noted 2026-12-28): ⌘Return no longer opens the Session from prompt history (ADR 0101), and MCP servers are the environment card's Connectors chip (ADR 0135).

## Decision

Part of the redesign after the "Claude Code UI — minimal" design.

- **Picker rows** (every Picker): at least `controls.bar + spacing.s` tall, a neutral highlight (primary 10%,
  `radius.bubble`), rows at chrome size + 0.5. A row can carry a **badge** (a pill on the trailing edge) and be
  **inline** (a monospaced title with its summary on the same line).
- **Commands** (`/`): inline rows `/name  summary`, the source ("built-in", "skill", "command", "plugin", with
  the scope) as the badge; no symbols. As wide as the composer.
- **Prompt history** (⌃R): the search field ("Recent prompts") with the scope beside it as a chrome button
  (this folder or "All folders", ⇥). **Return puts the prompt in the composer** (its command back as a Chip),
  **⇥ switches scope**, **⌘Return opens the Session** it was sent in. The project name shows only in the all
  folders scope. As wide as the composer.
- **MCP servers**: the header's button opens a popover with a switch per configured server (name monospaced,
  scope under it), All and None, and where the change applies. Turning every server on is "all" again (no
  flags, plugin servers included). A small mark on the button shows a limited choice.
- Left out for now (Dominik): signing in to a server, and a server's live status (it's only known from a
  running process's `system/init`, cli-facts).

## Why

Dominik chose the design and its keys (⇥ switches scope). Return inserting matches what a history recall is
mostly for; opening the old Session stays one modifier away.

## Consequences

- Tab no longer inserts a history prompt; anyone used to it gets the scope switch instead.
