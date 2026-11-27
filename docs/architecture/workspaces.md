# Workspaces

Module: `SessionIndex` (model and assignment), with the sidebar and breadcrumb in `AppUI`. ADR:
[0019](../decisions/0019-workspace-section-session.md).

## Model

**Workspace › Section › Session.** It lives entirely in our SQLite; Claude Code knows nothing about it.

```
workspace(id, name, sortOrder)
workspace_repo(workspaceId, path)                  -- repo folders, absolute, standardized
section(id, workspaceId, name, kind, repoPath?, sortOrder)   -- kind: repo | custom
session_assignment(sessionId, workspaceId, sectionId, manual BOOL)
```

- A Workspace holds a list of repo folders and can span several repos.
- Sections default to one per repo (`kind = repo`). Users can add custom Sections and drag Sessions between
  them (M2). A manual move sets `manual = 1` and is never overridden automatically.
- New Sessions pick their repo from the Workspace's repos. The chosen repo is the cwd.

## Auto-assignment

Sessions started anywhere (including in a plain terminal) are assigned by matching **the Session's cwd**
(from its entries, never from the encoded folder name, which is lossy) against Workspace repos:

1. Find repo paths that equal the cwd or are an ancestor of it. The longest match wins.
2. If exactly one Workspace has that repo, assign it to that Workspace's repo Section.
3. If none match, or several Workspaces share the repo, put it in the **Unsorted** inbox. **Never guess.**
4. A `relocated` entry (`relocatedCwd`) re-runs assignment unless the assignment is manual.

Symlinks and `/private/tmp` vs `/tmp`: compare standardized, symlink-resolved paths on both sides.

## UI

- Selecting another Workspace swaps the whole sidebar.
- Breadcrumb like Xcode's jump bar: `Client X › Frontend › fix auth flow` (M2). Clicking a segment opens
  the Picker with that segment's siblings.
- Sessions needing attention in *other* Workspaces show as a small count on the first breadcrumb segment
  (M1: on the Workspace switcher).
- Switching Workspaces offers to stop idle processes in the Workspace being left (M2).

## Naming

"Workspace", deliberately: not "Project" (collides with `~/.claude/projects`), not "Context" (the context
window), not "Space" (macOS Spaces). See the [glossary](../product/glossary.md).
