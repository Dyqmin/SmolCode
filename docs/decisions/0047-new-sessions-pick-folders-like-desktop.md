---
number: 0047
title: New Sessions choose their folder in the composer and file into Sections like the desktop app
status: accepted
date: 2026-11-27
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/architecture/workspaces.md, docs/architecture/cli-facts.md]
---
**Changed since** (noted 2026-12-28): who belongs to a Workspace, and removing, follow ADR 0049, and the last folder is kept per Workspace (ADR 0185).

## Decision

**Sections aren't folders; they're spaces for Sessions.** Starting a Session works like the desktop app:

- **The top bar's +** (and ⌘N) opens a new Session in the composer with the folder picked last
  preselected. There's no folder dialog first.
- **Each Section header has a +.** Its new Session preselects the Section's remembered folder
  (`section.defaultFolder`, else its repo) and files into that Section.
- **A folder chip under the composer** (`FolderChip`) changes the folder until the first prompt: No folder,
  recent folders (with search), or Open Folder… (a non-modal panel).
- **At the first prompt** the draft is fixed (`commitDraft`):
  - No folder gets its own scratch folder in the app's support folder (`Scratch/<date>-<id>`), never under
    `~/.claude`, like the desktop app's scratch folders.
  - Filing: started from a Section's + → that Section, which remembers the folder. From the top bar → the
    Section of that folder; when there's none, the folder is added to the Workspace as a repo, which makes
    a Section named after it. No folder → a custom Section "No folder", made when missing. All are manual
    moves.
  - The folder picked becomes the top bar's next preselection.
- **Remove from Workspace** (row menu): the Session goes back to Unsorted, and auto-assignment never puts
  it back in that Workspace (`session_removal`). Moving it into a Section, or Sort Automatically, undoes it.

Migration `v9-section-folders` adds `section.defaultFolder` and `session_removal`.

## Why

@Dyqmin compared it with the desktop app: you had to choose a folder before starting, there was no "no
folder" Session, and no way to take a Session out of a Workspace. Choosing a folder from the New Session
menu also froze the app (below).

## The freeze

Choosing a folder from the open panel left the app at 99% CPU with memory growing by hundreds of MB a
second. A sample showed the main thread inside `MCPDiscovery.servers`, called by the top bar's MCP menu:
its walk up the parent folders (`URL.deletingLastPathComponent()` until the path stops changing) never
ended for the folder URL it was given. The walk now goes over plain path strings and always ends at `/`
(`MCPDiscovery.ancestors`); the MCP server list is cached per folder for 5 s, so a redraw doesn't re-read
`~/.claude.json`; and no folder panel is modal any more. The exact URL form wasn't captured: the hang
reproduced once and not again by automated clicks.

## Replaces / alternatives considered

- **New Session menu: the Workspace's repos, or Choose Folder…** (a modal panel) before the composer.
