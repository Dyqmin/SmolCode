---
number: 0015
title: Inline Picker and leading Chip for commands; one Picker component for all lists
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/commands.md, docs/product/requirements.md, docs/architecture/layouts.md]
---
**Changed since** (noted 2026-12-28): in prompt history Return inserts and ⇥ switches scope (ADR 0093), and the Picker no longer switches Workspaces (ADR 0090).

## Decision

- One Picker component: a searchable list anchored to the composer with pluggable data source and actions,
  used for commands, prompt history, Workspace switching and breadcrumb segments.
- `/` opens the Picker only at the start of a message. Filter text is typed in the field itself. If nothing
  matches, or the user types a second `/` or a space without choosing, close and keep the literal text
  (paths like `/Users/...`).
- Accepting a command turns it into a Chip: a separate view left of the text view (not an
  `NSTextAttachment`). The empty field shows the command's argument hint. Backspace in an empty field turns
  the Chip back into `/name`. On send it serializes to `/name args`.
- Layered keys: Picker open → Esc closes, Enter accepts; otherwise Esc interrupts, Enter sends.
- Ranking: recently used, then fuzzy. Rows show source and scope.
- Prompt history (Ctrl+R): FTS5 search; Tab inserts, Enter jumps to the Session; restoring recreates the Chip
  if `/name` is in the registry.

## Why

One component means one interaction model and one place to tune performance and motion.

## Replaces / alternatives considered

- **Separate command palette dialog**: rejected; breaks typing flow.
- **NSTextAttachment chip**: rejected; awkward editing, selection and serialization.
