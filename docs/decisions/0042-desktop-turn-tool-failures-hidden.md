---
number: 0042
title: Failures of the desktop app's turn tools don't split out of their step group
status: superseded by 0043
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/read-model.md]
---
## Decision

Narrows ADR 0037's error rule: a failing `mcp__ccd_*` step (the desktop app's turn tools, `update_plan` and
`wrap_up`) stays inside its step group. It doesn't split out, doesn't mark the group as failed, and doesn't
add "✗" to the summary. Expanded, the step still shows that it failed. Every other failing step is still split
out into its own, always expanded group.

## Why

@Dyqmin found a red, expanded "Updated the plan" group in a desktop Session: `wrap_up` had refused an action
with an error result meant for the model. The desktop app hides these tools, failures included, and the
failure says nothing about the user's work. Showing it as an error drew attention for no reason (principle:
protect attention).

## Replaces / alternatives considered

- **Hiding the step entirely when expanded:** kept visible, so the group still shows everything that ran.
