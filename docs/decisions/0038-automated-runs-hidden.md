---
number: 0038
title: Automated runs are hidden
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/architecture/workspaces.md, docs/architecture/read-model.md, docs/architecture/commands.md]
---
## Decision

Automated runs (Sessions whose cwd is inside a temp folder, typically `claude -p` started from a Claude
session's scratchpad) are not shown anywhere: not in Sections, Unsorted, Workspace counts or prompt history,
and no longer as a list under their parent or in a Temporary group.

The index keeps classifying them (`isRun`, `runParentId`, migration `v5-runs`, `RunClassifier`) so the
queries can leave them out.

This supersedes ADR 0036.

## Why

- @Dyqmin found the folded run lists under the parent Session brought no value, and the official desktop app
  doesn't show these runs either.

## Replaces / alternatives considered

- **Fold runs under their parent, plus a Temporary group** (ADR 0036): built, then dropped as noise.
- **A setting to show them**: nothing asks for it yet; it can come back as a toggle if needed.
