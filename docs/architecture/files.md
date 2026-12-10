# Files panel

Modules: `Files` (data, no UI) and `AppUI` (`FilesModel`, `FilesPanel`, `FilesPathBar`, `FileOutline`,
`CodeTextView`, `FileComments`, `CodeComments`, `FindInFiles`). ADRs: [0112](../decisions/0112-files-panel.md), [0113](../decisions/0113-files-panel-header-path-segments-and-hideable-tree.md),
[0114](../decisions/0114-code-comments-from-the-files-panel.md) (code comments). Highlighting: [ADR 0111](../decisions/0111-giallo-textmate-highlighting.md).

## What it shows

The selected Session's folder (`AppModel.selectedSessionFolder`), as a tree with a filter, and the files you open
from it in a read-only viewer, a tab each. Component `filesPanel`, beside the Session's panel; Session ▸ Show Files
(⌘⇧E) and the top bar's folder button toggle it (`AppModel.filesPanelOpen`, remembered).

## Data (`Files` module)

- `FileListing.load(folder)`: in git, `GitRepo.files(in:)` (`git ls-files -z --cached --others --exclude-standard`
  minus `--deleted`, read from git's bytes into an array of the exact size, then sorted and each file kept once in
  place: no `String` of the whole output, no array of substrings, no copy or set of the paths, which stayed in the
  footprint as freed pages) and `GitRepo.marks(in:)` (`git status --porcelain=v1 -z`, paths made relative to the folder
  with `rev-parse --show-prefix`). Outside git, or when git fails, a walk that skips `.git`, `node_modules`,
  `.build`, `DerivedData` and the like, stopping at 50,000 files (`truncated`). Paths are relative and sorted by
  UTF-8 bytes; `FileListing` keeps an array that comes sorted rather than a sorted copy.
- `FileTree`: a folder's children by binary search over the sorted paths (everything under `a/` sits together;
  after a subfolder's first path the search jumps to `<name>0`, since `0` follows `/`). Folders first, then files,
  in Finder's order. Nothing per folder is built ahead. An `Entry` holds only its path and whether it's a folder
  (the name is worked out when asked): a file's path is the listing's own string.
- `FuzzyMatch`: the query's letters in order; word starts, runs, the file name and an exact name (without
  extension) rank higher; shorter paths win ties. The best 200, with matched offsets for bolding.
- `FileContent.read`: text up to 1 MB; a NUL in the first 8 KB means binary; invalid UTF-8 decodes with
  replacement characters.
- `FolderWatcher`: FSEvents on the folder, folder-level events coalesced over 1 s.
- `ContentSearch` (Find in Files, ADR 0118): `rg --json` in the folder (`--hidden`, the walk's skipped folders as
  `!name/` globs, `--max-filesize` 1 MB, `--max-count` 200, `--no-config`, `--fixed-strings` unless Regex, `-i`
  unless Match Case, `-w` for Words, the query after `--regexp`). Output is read as it comes, split on `\n`
  (not `AsyncLineSequence`, which also splits on U+2028, which JSON leaves raw), each `match` event decoded;
  byte offsets become UTF-16 offsets of the line; lines over 600 units keep a part around the first match
  (`textOffset`). Stops the process at 2,000 matches or when the caller stops listening; exit 2 with nothing
  found throws ripgrep's message (a bad pattern). `ContentSearch.ripgrep()` finds `rg` on `PATH`, then in
  `/opt/homebrew/bin`, `/usr/local/bin`, `~/.cargo/bin` and the like.

## State (`FilesModel`, AppUI)

- `attach(folder)` when the panel shows (or the Session changes): starts the watcher, lists, reopens the folder's
  tabs; `detach()` when it hides: stops watching and drops the listing and open files, keeping only which files
  were open and which folders expanded, per folder, for this run.
- A change in the folder lists it again and reloads an open file whose modification date changed. When only git's
  marks changed (a file was edited), the listing keeps its paths and the tree stays (`marksGeneration`): the rows
  on screen take the new marks. A rebuild would make every row again and expand every open folder anew.
- Tabs: at most 8 (the oldest unselected closes). A tab's file loads when the tab is first selected (tabs
  restored with the folder cost nothing until looked at), off the main thread; it shows plain, then highlights
  off the main thread (`Highlighter.packedSpans`, up to 1,000,000 UTF-16 units; lines over 10,000 stay plain,
  ADR 0140), one file at a time (opening several at once would run their highlights together and raise the peak).
- Only the shown tab holds its text. A tab that's left drops its text and keeps its colours as `PackedSpans`
  (4 bytes a span: gap, length and role packed in a `UInt32`, a long form for what doesn't fit; `HighlightSpan`
  is 32). Selected again, it reads the file again (~1 ms for 900 KB) and keeps the spans when the modification
  date is the same, else highlights again. A highlight still queued when its tab is left is cancelled.
- The viewer keeps one `CodeTextView` while a tab's text is read again: swapping it for a spinner rebuilt the
  `NSTextView` on every switch, and each rebuilt one kept ~2 MB.
- Marks: a file's from `git status`; a folder's is modified when anything in it is, else added.

## Views

- `FilesPanel`: a `ContentPanel` with `FilesHeader` across the top (tabs, the tree's toggle, close; the path bar
  and ⋯ actions), then the viewer (leading) and the tree (trailing; hidden when `filesTreeShown` is off), a resize
  handle at the panel's leading edge (480–1400 pt, default 640) and one between viewer and tree (180–480 pt, at
  most half the panel).
  It takes its remembered width when there's room and narrows first; below 280 pt it shows "Not enough room".
- The Layout's horizontal stack is `PanelRow` (Layouts): every child gets its minimum, then bounded children
  (Files, side chat) get the extra up to their maximum, then the Session's panel (minimum 360 pt) the rest, so the
  row never overflows the window.
- `PathBar` (`FilesPathBar.swift`): the shown file's path as segments; each opens a popover with `FolderList`, a
  small lazy tree of the segment's folder (the file's own segment: the folder it's in) built from `FileTree`, the
  folders down to the shown file open and the file marked. Choosing a file opens it.
- `FileOutline`: `NSOutlineView` (source-list style on the panel's surface); a click opens a file or toggles a
  folder; moving the selection opens a file; the selection is only what was chosen in the tree (selecting a tab
  doesn't move it), restored without scrolling when the rows are rebuilt; the context menu has Attach as Context (files, with a Session; ADR 0141: `AppModel.attachFile` puts `@path` in the
  composer, whose `ComposerTextView` draws mentions of existing files as `FileMentionAttachment` tokens via
  `FileMentions`, and opens one on click with `AppModel.openMentionedFile`; `PromptBubble` draws them in `PromptTextView`; both text views are
  `MentionTextView`s, which give the hand pointer, click-to-open, the file menu and plain `@path` copies; a reply's file links go through `ReplyNSTextView.clicked(onLink:at:)` to
  `AppModel.openLinkedFile`), Open, Open in Default App, Reveal in Finder,
  Copy Path, Copy Relative Path. While filtering it shows the matches as a flat list.
- `CodeTextView`: TextKit 1 `NSTextView`, non-contiguous layout, read-only and selectable, find bar, wrapping (not
  in a file with a line over 10,000 characters: a horizontal scroller instead, ADR 0140), 12 pt monospaced; `LineNumberRuler` numbers each line's first fragment, drawing only visible lines.
  Syntax colours are worked out while drawing (the layout manager delegate's temporary attributes, `SpanColors`:
  the packed spans with a checkpoint every 64 spans, drawing's in-order lookups continuing from the last), so the
  text storage holds no attribute per span (a 900 KB file has ~100,000, 3 MB) and showing a file applies none. A
  mark's text colour wins.
- Code comments (ADR 0114): `CodeTextView` takes `cards` (a SwiftUI view per line) and `onAddComment`.
  `LineNumberRuler` tracks the pointer over the text and the gutter, draws + before the hovered line's number
  and calls `onAddComment` on a gutter click (not over a card). The text view's delegate puts Add Comment first in
  its right-click menu, for the lines the selection touches (or the clicked line); a range's card sits under its
  last line (ADR 0116). With a selection the menu also has Attach as Context (ADR 0117): the selected text waits
  in the composer as a `CodeExcerpt` and is sent as a Quote with its source (`<!-- attach: /abs/path:L17 -->`). Each line with cards gets paragraph spacing as tall
  as its cards (heights reported by the cards themselves), and each card's `NSHostingController` view is placed in
  that space, below the line's last fragment; widths follow the text container. `FileViewerPane` builds the cards
  from `AppModel.pendingComments` for the shown file, plus the comment being written or edited.
  `CodeCommentText` writes the desktop app's text (through `PromptComments`, ReadModel, which reads it back); `AppModel.takingComments` puts it before the message when
  sending. A chip's click calls `showFile(path, line:)`: the panel opens, the file opens (after attaching, if
  the panel was closed) and `FilesModel.reveal` scrolls the line to the middle.
- A row (`Node`) holds its entry and, once opened, its children: 48 bytes; a filter match is a `MatchNode`.
  Finding the chosen row again after a rebuild walks down its folders from the top, through rows already made (a
  table of rows by path cost 3 MB with 55,000 rows open; walking every row took 14 ms, when it followed the open
  file on every update).
- A row's icon isn't the cell's `imageView`: the source list sizes that by depth (top-level icons larger). Icons
  are the JetBrains set's SVGs (`FileIcons`, ADR 0139), loaded once each as `NSImage` and sized to 16 pt; the tree's image draws
  the light or dark version for the appearance it's drawn in, the path bar's SwiftUI rows pass their color scheme.
- Rows are `FileRowView`s, taken from the outline's reuse queue (`makeView(withIdentifier:)`; the outline queues
  every row view scrolled away, so a new one each time kept every row ever shown, ~20 KB each), which draw the
  selection and hover like a Session row (ADR 0139) in `drawBackground`
  (the outline's `selectionHighlightStyle` is `.none`: the source list's own selection is a blue effect view that
  never calls `drawSelection`), and color the cell's
  name themselves (`interiorBackgroundStyle` stays `.normal`).
  `FileOutlineView` tracks the row under the pointer, not each row: it updates the hover on mouse moves, scrolls
  and layout, so rows scrolled under a still pointer don't stay hovered.

## Find in Files (ADR 0118)

`FindInFilesModel` (AppUI) holds one dialog's query, options (remembered in `UserDefaults`), the matches sorted by
path then line as batches arrive, and the highlighted one (it follows the first match until the user moves).
A search starts 120 ms after the last change and cancels the previous one (which stops its process). The
preview reads the highlighted match's file only when it differs from the shown one, then highlights it off the
main thread like a tab; `CodeTextView.marks` washes the matches with layout-manager temporary attributes (the text
and its colours are untouched; marked runs take the text colour). Each visible row highlights its own line off
the main thread when it appears (`MatchRow`, ADR 0119). Opening calls `AppModel.showFile(path, line:)`, the code-comment chips' path.
Presented from `AppModel.findInFilesRequest` (the selected Session's folder).

## Measured

`FilesPanelTests` (MemoryTests, `swift test --filter FilesPanelTests`, ~70 s): a synthetic git repo of 50,000
committed files in 5,520 folders, a few changed, and 8 TypeScript files of ~900 KB. 2026-12-10, Debug, 3 runs
(`FILES_PANEL_VMMAP=<dir>` and `FILES_PANEL_HEAP=<dir>` write `vmmap --summary` and `heap` per phase):

| | Footprint | Live heap |
|---|---|---|
| Listed (50,018 paths, marks) | +7.3 MB | +5 MB |
| Every folder expanded and scrolled through (55,539 rows) | +18–19 MB | +12 MB |
| 8 tabs of the largest files, highlighted (780,000 spans) | +27–29 MB | +12–13 MB |
| Closed | heap back to the window's, +1–6 MB (TypeScript's grammar, kept) | |

The panel was 149 MB (+112 MB of row views kept, see Views) and before that, 2026-12-04, listed +15 MB, expanded
+25 MB, tabs +28–36 MB (heap +18 MB). Listing from git's bytes in place saved ~8 MB; rows of 48 bytes (path and
children only) and no table by path −6 MB of heap at 55,000 rows; colours drawn from the spans −3 MB of heap for the
shown tab and ~10 MB of footprint over 8 tab switches. What's left of the tree is mostly the outline's own (~6.5 MB
of heap at 55,000 rows); peak 220 → ~90 MB. Of the rest, a highlight in isolation leaves +13 MB of footprint for
+3 MB of heap (freed pages the allocator keeps).

Speed, median of 5 (ms): expanding a folder 4.1 with 46 rows shown, 5.3 with 55,429; the longest main-thread
stretch while an expansion animates 10–14; a tree update 0.0 either way. Row count doesn't slow
expanding or its animation.

The tabs were +49 MB / +45 MB with 32-byte spans and every tab's text kept; packed spans and only the shown
tab's text brought them to the row above, and switching back to a big tab from 155 to ~65 ms (one colour per
role instead of a name lookup per span). Colours are identical (checked span by span on TypeScript, Swift,
Markdown, JSON, Rust, CRLF and emoji files).

Measured and not taken:
- **A compact tree:** paths in one byte buffer with offsets, a parent-index tree, outline items as indices
  instead of `Node` objects, git's output parsed while it streams, a byte-level fuzzy filter. Panel 39 → 22 MB
  footprint (2026-12-05; the panel is ~26 MB without it since 2026-12-10), 364 → 200 B a row, filter 27–41 → 3–6 ms a keystroke (Release) on 50,000 paths; ~700 lines of
  unsafe-pointer code and small behaviour changes, for a saving only very large repos see. Worth it if they
  become a target; `fts(3)` would also walk a non-git folder ~9× faster than `FileManager`.
- **giallo without its per-token Strings** (a patched crate): a highlight's transient memory 20 → 6 MB, but no
  lower footprint and a fork of an EUPL crate to maintain.
- **Highlighting only visible lines** from tokenizer checkpoints: under 0.5 MB a tab left to save.
- `malloc_zone_pressure_relief` after a highlight: frees nothing (the kept pages still hold live blocks).

## Not yet

Selecting the match (not just its line) when Find in Files opens a file. Not planned: highlighting a file when its row is hovered (a
prefetch); files of 3–5k lines are already large and highlight quickly enough (decided by @Dyqmin, 2026-12-05).
