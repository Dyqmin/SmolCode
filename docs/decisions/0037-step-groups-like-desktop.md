---
number: 0037
title: One step group per stretch between prose, like the desktop app; CLI events aren't prompts
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md]
---
**Changed since** (noted 2026-12-28): a failing step stays in its group (ADR 0043), and the desktop app's Task list and Next step calls have rows of their own (ADRs 0104, 0143).

## Decision

The transcript groups steps the way the official desktop app does: one collapsed group per stretch between
agent text and prompts. Thinking-only lines and CLI events (background task finished, subagent hand-back)
join the group instead of breaking it, and the summary lists what happened in order, comma-separated.
Thinking and the desktop app's turn tools (`mcp__ccd_*`) are left out of the summary.

User lines the CLI injected (`origin.kind` other than `human`, or `promptSource: "system"`) are never the
user's prompts: no bubble, no title, no prompt history.

One difference stays: a failing step is still split out into its own, always expanded group (principle:
errors stay visible), where the desktop app keeps it inside the group.

## Why

- @Dyqmin compared a real Session side by side with the desktop app: ours alternated "Thinking" and
  one-command rows, and showed a task notification as their own message. They asked for the same grouping.

## Replaces / alternatives considered

- **Thinking as its own row** (M1a): it broke every run into one-step groups.
- **Folding errors into the group like the desktop app**: hides failures one click away; kept split for now,
  listed in the review notes.
