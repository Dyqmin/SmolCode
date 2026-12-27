---
number: 0112
title: Files panel beside the Session, a native file tree and a read-only code viewer
status: accepted
date: 2026-12-04
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/architecture/layouts.md, docs/architecture/overview.md, docs/architecture/files.md]
---
**Changed since** (noted 2026-12-28): the filter is gone (ADR 0145), the panel is a tab of the side pane (ADR 0194), and ignored files show, dimmed (ADR 0203).

## Decision

A **Files panel** beside the Session, like the desktop app's: a file tree of the Session's folder and a read-only
code viewer. Component `filesPanel`, in the default Layout between the Session's panel and the Side chat panel; no
width while closed. Opened from the top bar's Files button, Session ▸ Show Files (⌘⇧E).

- **Inside the panel:** the viewer on the leading side (a tab per open file, its path, the code), the tree on the
  trailing side with a filter field on top, as in the desktop app. Both edges resize by dragging; widths are
  remembered (panel 480–1400 pt, default 640; tree 180–480 pt).
- **It gives way, the Session doesn't:** the Layout's horizontal stack becomes `PanelRow`, which gives every
  child its minimum, then bounded panels (Files, side chat) their width, then the Session's panel (minimum 360 pt)
  the rest; the row never overflows the window. Below 280 pt the panel says there isn't enough room.
- **Native.** The tree is an `NSOutlineView` (only visible rows exist, children load on expand). The viewer is a
  read-only AppKit text view: selectable, ⌘F finds, lines wrap, line numbers in a ruler, 12 pt monospaced like the
  diff. It never edits: "Open in Default App" and "Reveal in Finder" hand the file over.
- **Which files:** in git, `git ls-files --cached --others --exclude-standard` (what `.gitignore` hides stays
  hidden) minus deleted files, and `git status` for markers: a dot on changed files (orange modified, green new)
  and on folders holding them. Outside git, the folder is walked,
  skipping VCS folders and `node_modules`, up to 50,000 files. `git` runs as a short process, as for branches
  (ADR 0060), and only while the panel is open.
- **Live:** FSEvents on the folder while the panel is open (coalesced, then one re-list); nothing watches or runs
  while it's closed. The open file reloads when it changes on disk.
- **Filter:** fuzzy match over relative paths (letters in order, ranked by matches at word starts and in the file
  name), shown as a flat list of the best 200. Content search ("?") comes later.
- **Highlighting:** giallo (ADR 0111), off the main thread; the text shows plain first. Files up to 1 MB of text
  are shown; larger or binary files get a note with "Open in Default App". Highlighting's length limit rises from
  200,000 to 1,000,000 UTF-16 units (about 30,000 lines, ~0.2 s off the main thread).
- **Memory:** the path list and open files live only while the panel is open, for the Session's folder; at most
  8 tabs (opening a ninth closes the oldest).

## Why

- Reading the code a Session works on without leaving the app was the desktop app's main thing we lacked; read-only
  keeps SmolCode a viewer, not an editor (the user's editor stays one click away).
- Native views keep memory proportional to what's visible (principles); a web view was measured and rejected
  (ADR 0111).
- `git ls-files` gives exactly what the user sees in their editor's tree, in milliseconds, without parsing
  `.gitignore` rules ourselves.

## Replaces / alternatives considered

- **`HStack` with a layout priority for the panel:** an `HStack` splits space between flexible views evenly and
  overflows the window when their minimums don't fit; the priority doesn't pass through the component registry's
  `AnyView`.
- **SwiftUI `List`/`OutlineGroup` for the tree:** measures every row and handles lazy children poorly in big repos.
- **A table of drawn lines for the viewer (like the diff):** no text selection across lines, no find bar.
- **A sheet like Changes:** the desktop app keeps files beside the conversation, readable while Claude works.
- **Content search now:** later, with `git grep` or ripgrep (decided by @Dyqmin).
