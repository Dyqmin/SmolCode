# Files panel

Modules: `Files` (data, no UI) and `AppUI` (`FilesModel`, `FilesPanel`, `FileOutline`, `CodeTextView`). ADR:
[0112](../decisions/0112-files-panel.md). Highlighting: [ADR 0111](../decisions/0111-giallo-textmate-highlighting.md).

## What it shows

The selected Session's folder (`AppModel.selectedSessionFolder`), as a tree with a filter, and the files you open
from it in a read-only viewer, a tab each. Component `filesPanel`, beside the Session's panel; Session ▸ Show Files
(⌘⇧E) and the top bar's folder button toggle it (`AppModel.filesPanelOpen`, remembered).

## Data (`Files` module)

- `FileListing.load(folder)`: in git, `GitRepo.files(in:)` (`git ls-files -z --cached --others --exclude-standard`
  minus `--deleted`) and `GitRepo.marks(in:)` (`git status --porcelain=v1 -z`, paths made relative to the folder
  with `rev-parse --show-prefix`). Outside git, or when git fails, a walk that skips `.git`, `node_modules`,
  `.build`, `DerivedData` and the like, stopping at 50,000 files (`truncated`). Paths are relative and sorted by
  UTF-8 bytes.
- `FileTree`: a folder's children by binary search over the sorted paths (everything under `a/` sits together;
  after a subfolder's first path the search jumps to `<name>0`, since `0` follows `/`). Folders first, then files,
  in Finder's order. Nothing per folder is built ahead.
- `FuzzyMatch`: the query's letters in order; word starts, runs, the file name and an exact name (without
  extension) rank higher; shorter paths win ties. The best 200, with matched offsets for bolding.
- `FileContent.read`: text up to 1 MB; a NUL in the first 8 KB means binary; invalid UTF-8 decodes with
  replacement characters.
- `FolderWatcher`: FSEvents on the folder, folder-level events coalesced over 1 s.

## State (`FilesModel`, AppUI)

- `attach(folder)` when the panel shows (or the Session changes): starts the watcher, lists, reopens the folder's
  tabs; `detach()` when it hides: stops watching and drops the listing and open files, keeping only which files
  were open and which folders expanded, per folder, for this run.
- A change in the folder lists it again and reloads an open file whose modification date changed.
- Tabs: at most 8 (the oldest unselected closes). A file loads off the main thread, shows plain, then highlights
  off the main thread (`Highlighter`, up to 1,000,000 UTF-16 units).
- Marks: a file's from `git status`; a folder's is modified when anything in it is, else added.

## Views

- `FilesPanel`: a `ContentPanel` with the viewer (leading) and the tree (trailing), a resize handle at the panel's
  leading edge (480–1400 pt, default 640) and one between viewer and tree (180–480 pt, at most half the panel).
  It takes its remembered width when there's room and narrows first; below 280 pt it shows "Not enough room".
- The Layout's horizontal stack is `PanelRow` (Layouts): every child gets its minimum, then bounded children
  (Files, side chat) get the extra up to their maximum, then the Session's panel (minimum 360 pt) the rest, so the
  row never overflows the window.
- `FileOutline`: `NSOutlineView` (source-list style on the panel's surface); a click opens a file or toggles a
  folder; moving the selection opens a file; the context menu has Open, Open in Default App, Reveal in Finder,
  Copy Path, Copy Relative Path. While filtering it shows the matches as a flat list.
- `CodeTextView`: TextKit 1 `NSTextView`, non-contiguous layout, read-only and selectable, find bar, wrapping, 12 pt
  monospaced; `LineNumberRuler` numbers each line's first fragment, drawing only visible lines.

## Not yet

Content search (`?` in the filter, ADR 0112), highlighting a file when its row is hovered, Quote from the viewer.
