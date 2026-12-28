# Files and Changes

Modules: `Files` (data, no UI), `Git` (`GitChanges`) and `AppUI` (`FilesModel`, `FilesPanel`, `ChangesPanel`, `FilesPathBar`,
`FileOutline`, `CodeTextView`, `LineChanges`, `LineFolds`, `FileComments`, `CodeComments`, `FindInFiles`). ADRs: [0112](../decisions/0112-files-panel.md), [0113](../decisions/0113-files-panel-header-path-segments-and-hideable-tree.md),
[0114](../decisions/0114-code-comments-from-the-files-panel.md) (code comments), [0145](../decisions/0145-files-panel-lists-session-and-git-changes.md) (the Session and Git lists, diff tabs, folded unchanged lines), [0196](../decisions/0196-changes-is-its-own-pane-tab.md) (Changes as its own tab). Highlighting: [ADR 0111](../decisions/0111-giallo-textmate-highlighting.md).

## What it shows

Two tabs of the side pane ([ADR 0194](../decisions/0194-one-side-pane-with-tabs.md)), each a row of open files over a
read-only viewer and a list that can hide:

- **Files:** the selected Session's folder (`AppModel.selectedSessionFolder`) as a tree, and the files you open from it, as
  they are. Session ▸ Show Files (⌘⇧E) toggles it (`AppModel.filesPanelOpen`: the pane is open on this tab).
- **Changes** ([ADR 0196](../decisions/0196-changes-is-its-own-pane-tab.md)): the Session's or git's changed files, and
  their diffs, unchanged lines folded (see Changes). Session ▸ Show Changes (⇧⌘D) toggles it (`changesPanelOpen`).

## Data (`Files` module)

- `FolderReader.read(folder, in: root)` ([ADR 0203](../decisions/0203-the-file-tree-reads-open-folders.md)): one folder's
  contents from disk (`readdir`: a `URL` per file took more memory than the rows), folders first, then files, in Finder's order; without `.git`, `.DS_Store` and `.claude/worktrees` (ADR 0204: `RepoWorktrees`, also left out of the marks and the untracked list); nil when it can't be read.
  A symbolic link is a file, so the tree can't loop. A `FileEntry` holds only its name and whether it's a folder; its
  path is made from its folder's (`path(in:)`).
- Git's side (`RepoFiles.swift`, Git): `GitRepo.marks(in:prefix:)` (`git status --porcelain=v1 -z`, paths made relative to
  the folder with `prefix(of:)`, `rev-parse --show-prefix`) `GitRepo.matchingIgnoreRules(_:in:)`
  (`git check-ignore --no-index -z --stdin`: the rules alone, quick) and `GitRepo.ignored(_:in:)` (without `--no-index`: a tracked
  file is never ignored, but it compares each path with every tracked file). A path in a submodule makes both fail.
- `FuzzyMatch`: the query's letters in order; word starts, runs, the file name and an exact name (without
  extension) rank higher; shorter paths win ties. The best 200, with matched offsets for bolding. Unused since the
  tree's filter went (ADR 0145), kept for when it comes back.
- `FileContent.read`: text up to 1 MB; a NUL in the first 8 KB means binary; invalid UTF-8 decodes with
  replacement characters. `FileContent.lineCount`: the same limits, counting line breaks (and a last line without
  one), for an untracked file's `+N`.
- `FolderWatcher`: FSEvents on the folder, folder-level events coalesced over 1 s, given as paths relative to it. `.claude/worktrees` is excluded from the stream itself.
- `ContentSearch` (Find in Files, ADR 0118): `rg --json` in the folder (`--hidden`, the walk's skipped folders as
  `!name/` globs and `!**/.claude/worktrees/`, `--max-filesize` 1 MB, `--max-count` 200, `--no-config`, `--fixed-strings` unless Regex, `-i`
  unless Match Case, `-w` for Words, the query after `--regexp`). Output is read as it comes, split on `\n`
  (not `AsyncLineSequence`, which also splits on U+2028, which JSON leaves raw), each `match` event decoded;
  byte offsets become UTF-16 offsets of the line; lines over 600 units keep a part around the first match
  (`textOffset`). Stops the process at 2,000 matches or when the caller stops listening; exit 2 with nothing
  found throws ripgrep's message (a bad pattern). `ContentSearch.ripgrep()` finds `rg` on `PATH`, then in
  `/opt/homebrew/bin`, `/usr/local/bin`, `~/.cargo/bin` and the like.

## State (`FilesModel`, AppUI)

One object per pane tab (ADR 0196): `AppModel.files` (`kind` `.files`) and `AppModel.changedFiles` (`.changes`). Each has its
own open files, watcher, `attach` and `detach`, so closing one tab leaves the other alone. The Changes one never reads the
folder.

- `attach(folder)` when the tab is first shown (or the Session changes): starts the watcher, reads the open folders, reopens the folder's
  tabs; `detach()` when the pane tab or the side pane closes (not while another tab shows): stops watching and drops the tree's folders and open files, keeping only which files
  were open, which folders expanded, where the lists were scrolled and what git ignores (so it's dimmed from the start), per
  folder, for this run.
- **The tree** (`children(of:)`): `folders` holds the contents of each folder read. Opening the tab reads the Session's folder
  and the open ones off the main thread; a folder opened later is read at once, on the main thread, so its rows are there
  when it opens. A folder closed again stays read, until `detach`.
- **A change on disk** reads again, off the main thread, the folders in `folders` that changed and those below them (one moved
  into place only shows as a change of its parent). `generation` is bumped when one has other contents, and `FileOutline`
  updates that folder's rows. Open files whose modification date changed load again
  (`FileContent.snapshot`: a file written while it's read is read again, so its text never has a newer text's date). Of reads of one tab that
  overlap only the last one counts (`FilesModel.reads`), also when the tab was closed or the folder left in between.
- **Git's marks** (`FileTreeGitStatus`, told which folders the tree has read) come after: `loadMarks` (`git status`) and `checkIgnored` (one `check-ignore` for all the folders asked
  about, or one per folder, from inside it, when a submodule makes it fail; nothing is asked inside an ignored folder). What the rules
  match is dimmed at once; asked about only that, git then says what's tracked, which shows plain and is remembered
  (`Ignored.tracked`), so it doesn't dim for a moment at each check. One
  run of each at a time, and one more after it when asked meanwhile (ADR 0169). Each change on disk asks for both, since a
  `.gitignore` may have changed; changes only inside `node_modules`, `.build` or `DerivedData` don't, `.git` does. New ones
  bump its `generation`: the rows on screen take them, the tree stays.
- Tabs (`TabID`: a path and the list it was opened from, `.files` for the file as it is; in Changes a file can have a
  diff tab from each list): at most 8 in each model (the oldest unselected closes). A tab's file loads when the tab is first selected (tabs
  restored with the folder cost nothing until looked at), off the main thread; it shows plain, then highlights
  off the main thread (`Highlighter.packedSpans`, up to 1,000,000 UTF-16 units; lines over 10,000 stay plain,
  ADR 0140), one file at a time across both models (opening several at once would run their highlights together and raise the peak).
- Only the shown tab holds its text. A tab that's left drops its text and keeps its colours as `PackedSpans`
  (4 bytes a span: gap, length and role packed in a `UInt32`, a long form for what doesn't fit; `HighlightSpan`
  is 32). Selected again, it reads the file again (~1 ms for 900 KB) and keeps the spans when the modification
  date is the same, else highlights again (or takes the spans of the file's other tab, same date). A highlight still
  queued when its tab is left is cancelled.
- The viewer keeps one `CodeTextView` while a tab's text is read again: swapping it for a spinner rebuilt the
  `NSTextView` on every switch, and each rebuilt one kept ~2 MB.
- Marks: a file's from `git status`; a folder's is modified when anything in it is, else added.

## Views

- `FilesSplit` (`FilesPanel.swift`) is what `FilesPanel` and `ChangesPanel` share: the open files' tabs with the tab's own
  buttons after them (Files: Find in Files and the tree's toggle; Changes: the list's toggle), then the viewer
  (leading) under the shown file's path row, and the list (trailing) with a resize handle between them (180–480 pt,
  at most half the pane, laid out by `TreeSplit`). Each keeps its list's width and whether it shows (`filesTreeWidth`,
  `filesTreeShown`, `changesListWidth`, `changesListShown`). The pane has the width (300–1400 pt, default 640), the resize edge and "Not enough room" below 280 pt.
- The path row: Files has `PathBar` and the ⋯ menu; Changes has `DiffRow`, with the diff's controls (a `ViewThatFits`: with
  the buttons, or with them in the ⋯ menu).
- The panes' widths come from `PanelFrames` (Layouts, ADR 0202): every child gets its minimum, then bounded children
  (the side panels) get the extra up to their maximum, then the Session's panel (minimum 360 pt) the rest, so the
  row never overflows the window.
- `PathBar` (`FilesPathBar.swift`): the shown file's path as segments; each opens a popover with `FolderList`, a
  small lazy tree of the segment's folder (the file's own segment: the folder it's in) built from `FilesModel.children(of:)`, the
  folders down to the shown file open and the file marked. Choosing a file opens it. In Changes the path is plain text.
- `FileOutline`: `NSOutlineView` (source-list style on the panel's surface), in Changes under the list's switch
  (Session · Git, a segmented control); a click opens a file or toggles a
  folder; moving the selection opens a file; the selection is only what was chosen in the tree (selecting a tab
  doesn't move it), restored without scrolling when the rows are rebuilt; the context menu has Attach as Context (files, with a Session; ADR 0141: `ComposerStore.mention` puts `@path` in the
  composer, whose `ComposerTextView` draws mentions of existing files as `FileMentionAttachment` tokens via
  `FileMentions`, and opens one on click with `AppModel.openMentionedFile`; `PromptBubble` draws them in `PromptTextView`; both text views are
  `MentionTextView`s, which give the hand pointer, click-to-open, the file menu and plain `@path` copies; a reply's file links go through `ReplyNSTextView.clicked(onLink:at:)` to
  `AppModel.openLinkedFile`), Open, Open in Default App, Reveal in Finder,
  Copy Path, Copy Relative Path.
- `CodeTextView`: TextKit 1 `NSTextView`, non-contiguous layout, read-only and selectable, find bar, wrapping (not
  in a file with a line over 10,000 characters: a horizontal scroller instead, ADR 0140), 12 pt monospaced; `LineNumberRuler` numbers each line's first fragment, drawing only visible lines.
  Syntax colours are worked out while drawing (the layout manager delegate's temporary attributes, `SpanColors`:
  the packed spans with a checkpoint every 64 spans, drawing's in-order lookups continuing from the last), so the
  text storage holds no attribute per span (a 900 KB file has ~100,000, 3 MB) and showing a file applies none. A
  mark's text colour wins.
- The code view's parts (`AppUI/Code/`, ADR 0232): `CodeLines` (where a text's lines are) and `CodeShownText` (the way between the shown lines and
  the file's) are values. `CodeLineRoom` says where a line is and owns the room around it, with its order: cards, removed lines, a fold's bar.
  `CodeLineCards`, `CodeDiffLines` and `CodeFoldBars` put their things there; `CodeScrollPlace` keeps or reveals a place. The coordinator replaces the
  text, applies the changes in order, and does the colours, the marks and the menu.
- Code comments (ADR 0114): `CodeTextView` takes `cards` (a SwiftUI view per line) and `onAddComment`.
  `LineNumberRuler` tracks the pointer over the text and the gutter, draws + before the hovered line's number
  and calls `onAddComment` on a gutter click (not over a card). The text view's delegate puts Add Comment first in
  its right-click menu, for the lines the selection touches (or the clicked line); a range's card sits under its
  last line (ADR 0114). With a selection the menu also has Attach as Context (ADR 0117): the selected text waits
  in the composer as a `CodeExcerpt` and is sent as a Quote with its source (`<!-- attach: /abs/path:L17 -->`). Each line with cards gets room as tall
  as its cards (heights reported by the cards themselves; made by the layout manager's delegate, like a diff's
  removed lines, see Changes), and each card's `NSHostingController` view is placed in that space, below the line's
  text; widths follow the text container. `FileViewerPane` builds the cards from `ComposerStore.comments(of:)` for the
  shown file, plus the comment being written or edited.
  `CodeCommentText` writes the desktop app's text (through `PromptComments`, ReadModel, which reads it back); `ComposerStore.take(into:for:folder:)` puts it before the message when
  sending. Attach as Context gives the composer the keyboard: the floating one while the pane is maximized (ADR 0200), else the
  Session's. A chip's click calls `showCode(path, line:)`: in Changes when it's showing that file's diff,
  else `showFile`: the Files tab opens, the file opens (after attaching, if
  the tab was closed) and `FilesModel.reveal` scrolls the line to the middle.
- A row (`Node`) holds its entry, its folder's path (one string for all the folder's rows) and, once opened, its children: 64 bytes; a filter match is a `MatchNode`.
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

## Changes (ADRs 0145, 0196)

The list's switch (`FilesModel.mode` of `AppModel.changedFiles`: `session`, `git`; Session by default, per run) picks what the
list shows. A file opened from it opens in a **diff tab** (`TabID.mode`), which keeps showing that diff whatever the list
shows. `showChanges(focus:)` (the environment card's row, "Show diff") opens the tab on the Session list.

- **While hidden** (`FilesModel.showing`, which `ChangesPanel` sets from `changesPanelOpen`): the folder's changes and calls to
  `loadGit` only mark it `stale`; when it shows again, `catchUp` lists git's changes, reads the open files that changed and
  works out the diff.
- **Session list:** `ChangesStore` (`FileChanges.read`, [read-model](read-model.md), "Changes"), given to the
  model with `setSessionChanges` and kept as `sessionRows` (`ChangeRow`: path relative to the folder via
  `ReviewText.relative`, absolute outside it; a kind; `FileChange`'s counts), sorted by UTF-8 bytes. While it
  shows, `ChangesPanel` reads the changes again 0.5 s after the transcript's `generation` stops moving.
- **Git list:** `GitRepo.changes(in:)` (Git): against `HEAD`, or the empty tree (`git hash-object -t tree
  /dev/null`) before the first commit, `git diff --numstat` and `--name-status` with `-z --relative --no-renames
  --no-ext-diff --no-textconv`, and `git ls-files -z --others --exclude-standard`, three runs side by side. Kept
  as `FilesModel.git` (`GitState`: loading, not a repository, failed, loaded); listed again on the watcher's
  folder changes while the Git list shows, one run at a time (`gitRun`; a change meanwhile asks for one more,
  `gitAgain`: cancelling doesn't stop git's processes). `gitRefreshes` counts the runs.
- **Untracked files** fold under one `UntrackedNode` ("Unversioned Files" and their count), closed by default
  (`untrackedExpanded`, per run); their `ChangeNode`s are made when it opens, and the node is kept while the untracked
  files are the same. Every untracked row that shows (and those on screen after each git run) asks `UntrackedLineCounts`,
  batched per turn of the run loop, which reads the files off the main thread (`FileContent.lineCount`) only if
  their date isn't the one counted; its `generation` makes the rows on screen show them. `detach`
  forgets the counts and dates.
- **Rows** (`FileOutline`, one outline for both lists; each keeps its scroll position, `FilesModel.scrolled`): `ChangeNode` holds a
  `ChangeRow`; `FileCell` shows the icon, the name and its folder dimmed a step smaller (the path as tooltip;
  the folder is what's cut) and the counts, a deleted name struck through. The cell's name isn't its `textField`: the table set that one's text again in its own font and color,
  dropping the attributes; type-select names come from `outlineView(_:typeSelectStringFor:item:)`. A click or a
  moved selection calls `openChange` (the diff tab for the list shown); the row's menu has Open File (in
  Files).
- **Diff tabs:** the tooltip says what it compares with, and a file open from both lists has Session or Git after its
  name. The path row has the diff's `+N −M` (or No changes: a file that didn't change, or not any more, shows whole),
  Previous / Next Change, Show Whole File / Fold Unchanged Lines (`FilesModel.wholeFile`, every diff tab, per run)
  and Open File (`AppModel.openChangedFile`: the file in the Files tab, the middle of the lines in view revealed). A git diff tab asks for
  git's list if it isn't loaded (and lists again on the folder's changes while shown); the Session's changes are
  read again while a Session diff tab shows, as while its list does.
- **The shown diff tab's diff** (`LineChanges`: added lines as an `IndexSet`, removed lines by the line they sat
  before, and the Session's edits not found), with the file's line count: worked out off the main thread by
  `updateShownDiff` for the selected diff tab's text, keyed by tab, tab version and `sourceGeneration` (bumped when
  the Session's or git's changes change), so it's done once per text; it waits for git's list or the Session's
  changes until they're read. `diff(for:)` gives the last diff of the same tab while a new text's is worked out (the file changed, or its tab came back): the removed lines' room doesn't go and come back. Git: `GitRepo.hunks(of:in:)` (`git diff -U0`, the path as a `:(literal)`
  pathspec), each hunk's removed lines before its new ones; untracked and added files are all new. Session:
  `LineChanges(session:text:)` finds each successful `Edit`'s new text in the file (`memmem` over the text's
  UTF-8 in place, a third of `NSString`'s search; every place for Replace All; with CRLF line breaks too in a CRLF
  file), widens it to its whole lines and diffs the old and new lines (`LineDiff`); a `Write` makes every line new
  (200 edits in a 1.6 MB file: 0.28 s, Debug, off the main thread). `openChange` scrolls to the first change once
  the diff is known. `showChange(±1)`, the path row's Previous / Next Change, goes from the change last shown if
  it's still in the lines the view reports (`CodeTextView.onVisibleLines` → `visibleLines`), else from the middle
  of the view, wrapping.
- **Drawing** (`CodeTextView.diff`): `CodeDiffLines` makes the removed lines into `RemovedLines` blocks by the line
  they go under, or above the first line, made again when the code's color changes (theme). A block's height is
  arithmetic when its widest line fits (monospaced; a tab as a whole stop, non-ASCII as two characters); its own
  TextKit stack at the code's container width is made only to measure one that may wrap, when its line is laid out (`roomUnder`), and to draw it on screen
  (2,083 blocks in a 25,000-line file: first show 0.26 s, Debug). Each block is highlighted off the main thread on
  its own. Their room and the comment cards' is made by the layout manager's delegate
  (`layoutManager(_:shouldSetLineFragmentRect:…)`, `CodeLineRoom.grow`): a line's last fragment grows by its room, the first line's
  first fragment by the room above it (its baseline moves down), used rects included so the text view's height
  takes it (paragraph spacing was ignored after a last line without a line break and before the first line). A
  change of room invalidates only those lines' layout. A width change lays the text out again from the view outwards, so
  only the removed lines near it are measured at once (measuring all of them froze a diff of 1,000 wrapping blocks for
  0.74 s when the side pane maximized; now its longest frame is 50 ms). `CodeNSTextView.drawBackground` washes the added lines and
  draws the removed blocks for the lines being drawn, from their laid-out fragments (no positions kept, nothing laid
  out for lines off screen); `LineNumberRuler` washes the gutter the same way and puts line 1's number under the
  room above it; its hover hit-test uses each line's text rect, not the room. A selection's fill skips the removed
  blocks and fold bars (`CodeLayoutManager.fillBackgroundRectArray` clips them out), since the room is part of a
  line's fragment.
- **Folded unchanged lines** (ADR 0145): `FilesModel.folds(for:keep:)` gives a diff tab's `LineFolds` unless the
  whole file is asked for or nothing changed: each change with 3 lines either side (added lines, and the lines either
  side of where removed lines were), the code comments' lines (and the one being written) and the lines shown from
  folds (`OpenFile.expanded`); gaps under 4 lines show. The tab shows nothing until its diff is known (folded, it
  would show the whole file first). `CodeTextView` then holds only the shown lines: `FoldedText` puts them one
  after another (the last one without its line break when lines fold after it) and maps the shown text's lines and
  UTF-16 offsets to the file's. Everything given to the view or reported by it stays in the file's lines: cards,
  the diff, marks, reveals, the ruler's numbers (its width from the file's line count), the gutter's +, the menu's
  lines, Attach as Context and copying (across a fold: the folded lines' text too, `CodeNSTextView.writeSelection`),
  the visible lines; the syntax colours are the file's spans, looked up at the file's offset. Each fold is a bar
  (a line's height and a little more) in the room under the last line before it, after its cards and removed lines,
  or above the first line, over removed lines there: "N unchanged lines" with a wash, deeper under the pointer
  (pointing hand), and in the gutter one arrow for a fold of 20 lines or fewer, else ↓ (20 lines under the lines
  before it) and/or ↑ (20 over the lines after it). Clicking the bar shows all its lines, an arrow its 20
  (`onExpand` → `FilesModel.expand`). The text view's text is then replaced, the lines above the bar kept where they
  were; other changes of folds (the whole file asked for, a comment) keep the line at the top of the view in place
  (an anchor restored once the room is made, laying the text out up to it); a new version of the text alone keeps
  the scroll position (laying a 50,000-line file out up to a line near its end took ~4 s, Debug, on every reload).
  Folds worked out for an older text (the new one's diff not known yet) are fitted to the new text's lines. A blank
  last shown line keeps its line break (else it would be the empty line after the text, with no fragment for the
  bar), and the ruler numbers no empty line after the shown text. A reveal is for one tab (`reveal.tab`), not the
  file's other tab. A long file with a few changes is a short text: nothing of the rest is laid out.

## Find in Files (ADR 0118)

`FindInFilesModel` (AppUI) holds one dialog's query, options (remembered in `UserDefaults`), the matches sorted by
path then line as batches arrive, and the highlighted one (it follows the first match until the user moves).
A search starts 120 ms after the last change and cancels the previous one (which stops its process). The
preview reads the highlighted match's file only when it differs from the shown one, then highlights it off the
main thread like a tab; `CodeTextView.marks` washes the matches with layout-manager temporary attributes (the text
and its colours are untouched; marked runs take the text colour). Each visible row highlights its own line off
the main thread when it appears (`MatchRow`, ADR 0118). Opening calls `AppModel.showFile(path, line:)`, the code-comment chips' path.
Presented from `AppModel.findInFilesRequest` (the selected Session's folder).

## Measured

`FilesPanelTests` (MemoryTests, `swift test --filter FilesPanelTests`, ~70 s): a synthetic git repo of 50,000
committed files in 5,520 folders, a few changed, and 8 TypeScript files of ~900 KB. 2026-12-10, Debug, 3 runs
(`FILES_PANEL_VMMAP=<dir>` and `FILES_PANEL_HEAP=<dir>` write `vmmap --summary` and `heap` per phase):

| | Footprint | Live heap |
|---|---|---|
| Opened, no folder open (2026-12-23, ADR 0203) | +0.8 MB | +0.1 MB |
| Every folder expanded and scrolled through (55,539 rows; 2026-12-23) | +29 MB | +19 MB |
| 8 tabs of the largest files, highlighted (780,000 spans) | +27–29 MB | +12–13 MB |
| Closed | heap back to the window's, +1–6 MB (TypeScript's grammar, kept) | |

Until ADR 0203 the whole repository was listed on opening: +7.3 MB, and +18–19 MB with every folder expanded (a folder read
is kept beside its rows, and a name over 15 bytes is a string of its own). Reading the first folder takes 0.1–0.2 ms.

Before that, the panel was 149 MB (+112 MB of row views kept, see Views) and before that, 2026-12-04, listed +15 MB, expanded
+25 MB, tabs +28–36 MB (heap +18 MB). Listing from git's bytes in place saved ~8 MB; rows of 48 bytes (path and
children only) and no table by path −6 MB of heap at 55,000 rows; colours drawn from the spans −3 MB of heap for the
shown tab and ~10 MB of footprint over 8 tab switches. What's left of the tree is mostly the outline's own (~6.5 MB
of heap at 55,000 rows); peak 220 → ~90 MB. Of the rest, a highlight in isolation leaves +13 MB of footprint for
+3 MB of heap (freed pages the allocator keeps).

Speed, median of 5 (ms): expanding a folder 4–5 with 46 rows shown, 8 with 55,429 (2026-12-23, reading it from disk); the longest main-thread
stretch while an expansion animates 14–20; a tree update 0.0 either way. Row count doesn't slow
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
