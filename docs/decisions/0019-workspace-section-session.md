---
number: 0019
title: Workspace › Section › Session, named "Workspace"
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/architecture/workspaces.md, docs/product/glossary.md, docs/product/requirements.md]
---
**Changed since** (noted 2026-12-28): Sessions started elsewhere aren't assigned by their folder (ADR 0049; opt-in per Workspace, ADR 0128), and the jump bar is gone (ADR 0090). The hierarchy and the name hold.

## Decision

- Hierarchy Workspace › Section › Session. A Workspace holds a list of repo folders and their Sessions and
  can span several repos. Sections default to one per repo; users can add custom Sections and drag Sessions
  between them.
- New Sessions pick their repo from the Workspace's repos.
- Sessions started elsewhere are auto-assigned by matching cwd to a Workspace repo; no match goes to an
  "Unsorted" inbox. Never guess. The cwd comes from the JSONL entries, not the folder name (the encoding is
  lossy), and a Session's cwd can change (`relocated` entries); see
  [cli-facts](../architecture/cli-facts.md).
- Stored only in our SQLite.
- Breadcrumb like Xcode's jump bar; clicking a segment opens the Picker with siblings. Needs-you counts from
  other Workspaces show on the first segment.
- Named "Workspace", not "Project" (collides with `~/.claude/projects`), "Context" (context window) or
  "Space" (macOS Spaces).

## Why

Users work per client or theme across several repos; the CLI's per-cwd grouping doesn't express that.

## Replaces / alternatives considered

- **Group by `~/.claude/projects` folder**: rejected; one repo per group, no cross-repo sandbox.
- **Fuzzy auto-assignment**: rejected; wrong guesses are worse than an inbox.
