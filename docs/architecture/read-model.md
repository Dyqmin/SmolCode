# Read model

Modules: `ReadModel` (files → entries) and `SessionIndex` (entries → SQLite). ADRs:
[0002](../decisions/0002-jsonl-is-the-read-model.md), [0003](../decisions/0003-viewing-spawns-zero-processes.md),
[0004](../decisions/0004-sqlite-index-offsets-fts5.md), [0017](../decisions/0017-deterministic-catch-up-card.md).
File format facts: [cli-facts](cli-facts.md).

## Rules

1. Never write anything under `~/.claude` or `~/.codex` (ADR 0213). Open files read-only.
2. Never decode the folder name to get a cwd (the encoding is lossy). Use the entries' `cwd` field.
3. Unknown data is not an error. An unknown `type` or a malformed line becomes
   `TranscriptEntry.unsupported(UnsupportedLine)` (offset, length, sniffed type), which the debug view shows.
   The raw bytes are read on demand (`rawLine(at:)`), never kept in memory. Unknown fields are ignored, and
   an unknown content block becomes `ContentBlock.unsupported`.
4. Memory scales with what's on screen, not with file size.

## Reading a file

- **Line-oriented and streaming.** Read in chunks from an offset and split on `\n`. A trailing partial line
  (claude is mid-write) isn't consumed: `newOffset` stops before it.
- **Cheap skip of heavy lines.** `api-request`, `api-request-blob` and `api-request-shape` lines make up
  about 30 % of bytes and can be 2 MB each. Check the `"type":"…"` prefix of a line before decoding it, and
  skip these without allocating a JSON tree. The same goes for most `attachment` lines when only metadata is
  needed.
- **Type sniffing.** `LineSniffer` finds the top-level `"type"` in a line's first 1 KB without decoding it
  (it tracks nesting and strings, so it works when `type` isn't the first key).
- **Two decode levels.** *Metadata decode* (type, uuid, parentUuid, timestamp, cwd, message.id, usage,
  title fields, prompt text) for indexing. *Full decode* (content blocks) only for rows being displayed.
  Code: `TranscriptFileReader.readMetadata(from:upTo:)` (also skips attachment and file-history lines) and
  `readEntries(from:upTo:)`. `entry(at:)` decodes a single row on demand.
- **Grouping.** One API message spans several `assistant` lines that share `message.id` (one per content
  block, `apiBlockIndex`). Display groups by `message.id`. Identity, matching and dedupe use `uuid`.
- **Branches.** A rewind or an edit leaves the old branch in the file (cli-facts, "Rewind"). The outline
  shows only the current one: a user line (not a tool result) whose `parentUuid` isn't the previous main-chain
  line drops the rows after its parent (`TranscriptOutlineBuilder`, ADR 0059). It keeps a hash of each line's
  uuid → offset. The index and prompt search still see the old branch's prompts.
- **Pending rewind.** Until the rewound Session's next prompt lands, `TranscriptModel` hides the rows starting
  in a byte range (from the rewound prompt to what was read); lines appended later show. A Codex Session's go on in a new file: its model
  replaces this one once it's read (`SessionSelectionStore.showMoved`, ADR 0059). Asked for another file while one is read, it shows the last one.

## Codex files

`TranscriptFileReader` picks the format from the file name (`TranscriptFormat`): `rollout-…` is Codex. `CodexDecoder` turns its
lines into the same `EntryMetadata` and `TranscriptEntry`, so the outline, the rows and the changes work as they are
([codex-facts](codex-facts.md)). Two things differ:

- A call and its result are one line: two metadata entries at one offset. `entry(at:)` reads the call, `resultEntry(at:)` the
  result (for Claude Code, the result's own line).
- What a step does is its `ToolKind`, which Codex's lines give and Claude Code's tool names map to.

**One conversation, several files.** A fork's file, and the one a revert makes, only point at what came before (`history_base`).
`CodexRollout.segments` follows the chain, and `TranscriptFileReader` reads the files one after the other as one transcript: every
offset, and `FileStat.size`, counts from the start of the first. A missing file is left out, with what came before it.

**In the index** (ADR 0213; `CodexHome`, `SessionIndexer`):

- `session.harness` says which agent runs a Session, `session.threadId` is Codex's ID for it. A Session started here keeps the app's
  ID: `harness_thread` pairs the two before the file appears, unique by harness and ID (ADR 0235). Any other goes by its thread ID.
- A thread's latest file is its Session. When a revert makes a new one, the row is read anew from there. Until then the app goes by the file
  Codex named (`CodexSession.file`), as the row still has the old one.
- A side chat asked in a turn that a rewind took away is placed at the cut (`CodexRollout.offset(of:in:)`).
- Hidden like Automated runs: `codex exec`, subagents, Codex's reviewer (`CodexRollout.isAutomated`, from the file's first line; until
  that line is written the file waits). Archived threads aren't listed: Codex moves them out of `sessions`.
- Title: the name given in Codex (`session_index.jsonl`), else the first prompt, read as soon as it lands.
- Model and effort: the last `turn_context` line's, one per turn (ADR 0214).
- A prompt's text leaves out `<system-reminder>` spans, which the app puts in front for the agent (ADR 0205).
- `CodexWatcher` gives every thread that is open now, here or in a terminal, a watch of its own on its file: FSEvents doesn't see
  writes to a file that stays open. It also tells which threads are working (below, "Working").

## Offsets

Per Session the index stores:

| Field | Meaning |
|---|---|
| `readOffset` | How far the index has consumed the file |
| `lastSeenOffset` | Where the user last looked (recorded; unused since ADR 0122) |
| `size`, `inode`, `mtime` | For change and rewrite detection |

- On an FSEvents change for a file: if `inode` changed or `size < readOffset`, **rescan** (reset offsets to
  0, keep `lastSeenOffset` clamped). Otherwise read only `[readOffset, size)`.
- Sessions that aren't on screen are only **marked dirty** (size and mtime updated). Their new bytes are
  consumed when they're opened or when a cheap metadata pass runs on idle. A row already dirty isn't written
  again until it's consumed (ADR 0173): its consume reads to the file's end anyway, and each write re-runs every
  observation of the index. The indexer remembers the rows it saw dirty, so a Session streaming elsewhere costs a
  `stat` per change, no database read; a rewrite (new inode, or shorter than `readOffset`) is still caught.
- `lastSeenOffset` advances when the user has actually seen the end of a Session (the transcript is scrolled
  to the bottom while the window is key).

## Indexing metadata

The bootstrap assumption ("first lines for metadata") is only partly true (see
"Metadata for the index" in [cli-facts](cli-facts.md)):

- Scan forward from the start until the first real prompt: a `user` entry that's not `isMeta`, not a
  `tool_result`, and not a compact summary. That gives cwd, first prompt, start timestamp and git branch.
- Titles (`custom-title`, `ai-title`, `agent-name`) and `last-prompt` are appended throughout the file.
  They're picked up by the incremental read (everything past `readOffset`), with the latest value winning.
  For a first index of a large file, a bounded **tail read** (the last ~64 KB, aligned to a line start)
  gives the current title and last activity without reading the middle.
- Who started whom is in `nested_session`, and what a parent hasn't been told in `nested_note` (`v22-nested-sessions`,
  ADR 0205): the app's own data, not rebuilt from the JSONL.
- A name given in the app is in `session_name` (`v21-session-names`, ADR 0187), read with the sidebar
  (`SidebarSnapshot.names`, `SessionSummary.name`): not a `session` column, which the indexer would overwrite.
- `custom-title.json` in the session folder is an alternative title source.
- `relocated` entries update the Session's cwd (they matter for Workspace assignment).
- `~/.claude/history.jsonl` can seed prompt history quickly, but transcripts stay the source of truth.

## SQLite schema (M1, migration `v1-sessions`)

```
session(id PK, path, cwd, encodedFolder, title, titleSource, firstPrompt, lastPrompt, gitBranch,
        createdAt, lastActivityAt, size, inode, mtime, readOffset, lastSeenOffset, dirty,
        entrypoint, entrypointsSeen, model, lastUsageJSON, cacheTTL, lastCacheWriteAt, relocated)
prompt(rowid, sessionId → session, uuid, timestamp, cwd, text)   -- FTS5 external content
prompt_fts USING fts5(text, content='prompt')                     -- kept in sync by triggers
unsupported_entry(sessionId → session, offset, type)              -- debug view, raw read on demand
workspace / workspace_repo / section / session_assignment         -- see workspaces.md
```

Later migrations add `session.lastResponseAt` (`v3-last-response`), `session_mcp` (`v4-session-mcp`) and
`session.isRun` / `session.runParentId` (`v5-runs`: Automated runs, hidden by ADR 0038, classified from the cwd by
`RunClassifier` whenever the cwd is set or relocated), and `session.rootUuid` / `session.bornAt` plus an
index on `prompt.uuid` (`v7-forks`: fork families, ADR 0039; prompt search keeps one hit per uuid).
`v8-system-reminders` re-reads every Session once, so stored prompts lose their `<system-reminder>` spans;
`v10-pasted-content` does the same for `<pasted_content>` tags. `v12-side-chats` adds `session.isSideChat` and
`session.sideChatBranchUuid` (ADR 0074: a first message whose system reminder says the Session was forked "to ask
something on the side", or the desktop app's title "Side chat"); it re-reads only Sessions that share their
`rootUuid` with another. A Codex side chat has the place its file goes on from there, `<file ID>:<byte>` (`CodexRollout.Base.place`, ADR 0074). Side chats are left out of the sidebar, Unsorted and Session search queries (ADR 0100). `v13-mode-and-effort`
adds `session.permissionMode` and `session.effort` (ADR 0103), without a re-read. `v15-prompt-quotes` re-reads
Sessions with a stored prompt starting with a quote marker, so their titles and prompts lose the quotes (ADR 0110). `v16-prompt-comments` does the same for prompts starting with a code comment (``In `path` at line N:``,
ADR 0114), and `v17-attached-excerpts` for `<!-- attach: … -->` (ADR 0117). `v19-next-step` adds `session.nextStepRecap` and
`session.nextStepBlocked` (ADR 0144): the last main-thread `wrap_up`'s recap and `blocked`, read from its block head
in the metadata pass and cleared by the next real prompt, without a re-read. The sidebar snapshot lists the
blocked Sessions of every Workspace (`SidebarSnapshot.blocked`): they need you until the user sends anything. Unsorted ones are left out, since
no Workspace leads to them.
`v20-pull-requests` (ADR 0177) adds `session.branches`, `session.prOffset`, `session_pr` and `pull_request` (see
"Pull requests" below); rows read before it catch up from `prOffset`, without a re-read of anything else.

`v24-harness` (ADR 0213) adds `session.harness`, `session.threadId` and `harness_thread` ("Codex files" above); `v30-threads-per-harness` makes that
table again, unique by harness and thread ID instead of the ID alone, with every row (ADR 0235).
`v25-codex-models` (ADR 0214) re-reads Codex Sessions for their model and effort. `v26-codex-pull-requests` (ADR 0177) sets their
`prOffset` back to 0. `v27-context-fill` adds
`session.contextTokens` and `session.contextWindow`, and re-reads Codex Sessions for them. `v29-goal-titles` takes the command off
`firstPrompt` where it starts with `/goal`: such a Session is named by the objective (`SessionIndexer.titleText`).

A new Codex thread's file, a fork's most of all, can be read before `noteThread` has stored which Session it is. Its row then has the thread's ID; once the
Session is known, the row is replaced by one with the right ID, in the same write (`path` is unique, so inserting beside it would fail the whole scan).

The index is derived and safe to delete, except for the Workspace tables, `harness_thread` and `lastSeenOffset`, which only
exist here. GRDB migrations are versioned from day one; a shipped migration is never edited.

## Indexing flow (`SessionIndexer`)

The indexer reads the `projects` folder of every Account (ADR 0109): `~/.claude/projects` for the Default
Account, `<folder>/projects` for the others, and every Codex Account's folder (ADR 0228; `HarnessRegistry.sources`, `setSources` when Accounts change,
then a scan). A Codex folder made by copying another has its threads too: a Session stays with the first folder that has it, the default one first. A Session's Account is the one whose folder holds its file (`AppModel.account(of:)`);
paths and the session lock follow it.

1. **`scan()`** stats every `<folder>/<id>.jsonl` (subagent files are skipped). New files get a **quick
   pass**: head (up to the first real prompt) plus a 64 KB tail read. The row is usable in the sidebar but
   stays `dirty` with `readOffset = 0`. Changed files are only marked dirty; rewritten files are reset;
   deleted files are removed. Unchanged files are not opened. `mtime` is compared at millisecond precision.
2. **`consume(id)`** reads `[readOffset, size)` at the metadata level and folds it into the row (prompts
   into FTS5, titles with the latest winning, activity, usage, entrypoints, unsupported rows). It runs when
   a Session opens, and **`consumeDirty()`** runs it for everything else on idle, newest first.
   An open Session's outline is read apart from the index, so its rows never wait for the indexer.
3. **`ProjectsWatcher`** (FSEvents, file-level, coalesced) feeds `filesChanged(_:open:)`, which does step 1 for
   just those paths, and step 2 at once for the open Session: one write per change instead of a dirty mark and a
   read right after it (ADR 0174). Rows are written column by column (`updateChanges`), so an observation whose
   columns didn't change isn't run again: the sidebar's query reads no offsets (and no `dirty`), and reads
   `lastActivityAt` to the minute, so an append changes its result at most once a minute. `AppModel.selectedSession`
   is published again only when something an append doesn't move on its own changed (`ignoringAppends`: size,
   offsets, `dirty`, `lastActivityAt`): its views show none of those, and the transcript gets every size.

Measured on this machine's corpus (1,248 files, release build, 2026-11-27): quick pass 1.6 s, full
metadata pass 3.3 s, warm `scan()` 0.05 s, 0 unsupported lines. Re-run with
`INDEX_REAL_CORPUS=<db path> swift test -c release --filter RealCorpusBenchmark`.

## Transcript display

The table's code is in `AppUI/Transcript/` (ADR 0232): `TranscriptTable` and its coordinator tell the `NSTableView` about changed rows, in order;
`TranscriptRowBuilder` makes the rows' views, for the cells and for measuring; `TranscriptRowHeights` holds what is measured, stale or estimated;
`TranscriptRowsUpdate` works out which rows go, come and stay when the end changes; `TranscriptScrollPosition` takes and restores what the user
reads; `TranscriptResize` decides what a change of width measures, and freezes the other heights during a live resize.
A reply's text is in `AppUI/Reply/`: built (`ReplyTextBuilder`), cached and measured (`ReplyTextCache`) without a view, shown by `ReplyNSTextView`.

- **Outline from metadata, content on demand.** `TranscriptOutlineBuilder` (ReadModel) streams the file's
  metadata once (`forEachMetadata`, nothing accumulated) into `TranscriptRow`s: prompt, assistant message
  (grouped by `message.id`), tool run, compaction marker, compact summary, stopped, and unsupported (debug view
  only).
  Rows hold only line offsets and block kinds. It's incremental: as the file grows, only new bytes are read.
  The open transcript rebuilds after a replacement or truncation.
- **Returning to a Session.** `RecentOutlines` holds up to eight closed outlines within an estimated 16 MiB
  (ADR 0012). It drops the oldest first and skips any outline too large to fit. Reopening takes the builder
  out of the cache if the grouping settings and every file segment still match (path, device, inode, size
  and nanosecond change time). If the file only grew, just the new lines are read; a file
  rewritten in place can be longer too, so the 4 KB before the old end must still be the same (`Revision.continues`, also for the open
  transcript). The view publishes fresh rows from it and resumes tailing at the last
  complete line.
  In front of it, `RecentTranscripts` keeps the six transcripts left last whole (ADR 0237): rows, up to 60 of the rows decoded last
  (at most 1 MiB each by `RowContent.estimatedBytes`: text, step results, thumbnails), opened steps and measured heights
  (`TranscriptModel.measured`), within 8 MiB together with their outlines. One is shown again at once if its file is still that
  conversation (`isStillItsFile`), then read on; one pushed out leaves its outline to `RecentOutlines`. A pending prompt or
  rewind isn't kept with it: nobody tells a closed transcript (`reopened`).
  To time the first read and two reopens through row publication, run
  `OUTLINE_BENCHMARK=<transcript path> swift test -c release --filter benchmarkRecentOutline` in
  `Packages/SmolCodeKit`. This excludes drawing the table and indexing.
- **One table for every Session** (ADR 0237). On a switch `Coordinator.show` gives the table the other transcript, and its cells the other
  rows; the transcript that goes takes its heights and its reading place along (`leave`). So whatever remembers a row in a cell names
  the conversation too (`ShownRow`): every Session has a row at offset 0. What a row's view does goes through
  `TranscriptRowBuilder.with`, which drops it once another transcript is shown: an edit waits for the harness's answer, a visual reports its
  height when it likes. A new callback that reaches the table goes through it too. The table's `needsLayout` is set, or it's drawn once without rows.
- **Reading place** (`ReadingPlaces`, for every Session while the app runs): the first row on screen and its offset, taken when the
  transcript goes, and the file's `Revision` then: it holds in that conversation, whatever was added since, not in another one at the same path. It opens there, the rows that fill the screen measured first (`goToPlace`); without one, at its end. Left near enough to the
  end to follow it (`isAtEnd`, which counts what the composer covers), it opens at the end if it has new rows.
- Metadata includes each line's block kinds (`BlockHead`: type, tool name, tool-use ID, error flag) but never
  their payloads; tool-result text (often whole files) isn't decoded at this level.
- **Images in prompts** (ADR 0170): the outline knows only how many (`EntryMetadata.imageCount`, from the block
  kinds). Decoding a prompt row reads its line again for the images (`PromptImages`, base64, often megabytes) and
  keeps 256 px thumbnails (`ShownImage`); Quick Look reads the line once more, and so does sending the
  images again (an edit, a rewind, a fork from the prompt: `ShownImage.originals`, ADR 0170). A prompt of images only has empty
  text and still counts as a prompt. A tool result's images (`ToolResult.imageCount`) get no thumbnail until
  the step is opened; then the line is read once for all of them, off the main thread.
- `TranscriptModel` (AppUI) decodes a row's lines with `entry(at:)` only when the row is shown (`TranscriptRowDecoder`), and keeps
  the last 200 it decoded: the one decoded first goes first, also when it was just used. Which of the outline's rows show is
  `TranscriptVisibleRows`: rows a pending rewind hides count as never written, so the next step card of the turn before is back.
- **Messages sent during a turn** are `attachment` lines (cli-facts). `LineSniffer` tells them from the other attachments,
  which are skipped unread, and the decoder reads the user's as `user` lines (`EntryMetadata.isQueuedPrompt`): prompts
  where Claude got them, never the start of a branch.
  While one waits, it's drawn below the replies still streaming (`SessionRuntime.liveRows`), whose lines land first.
  Several can wait at once (`pendingPrompts`); those the turn didn't get are shown as the one prompt the CLI makes of them.
  A reply's line can also be read before its stream events are handled: `writtenLines` keeps it from showing twice.
- **Sending a prompt ends the turn before it at once** (`TranscriptModel.notePromptSent`), not when its line is read: the next
  step collapses and the last reply keeps its files, whatever `turnLive` says in between.
- **Forks** (ADR 0176): a fork before its first prompt reads its parent's file (`ForkPreview`), cut after the line
  the fork keeps last (`TranscriptOutlineBuilder.offset(ofLine:)`, from the main-chain uuid map branch detection
  keeps). `forkPoint` is the row the "Forked from" line goes under (`RowMarkers`, with the side chat markers):
  the preview's last row, or for a started fork (`ForkOrigin` from the index) the row before its first prompt
  after the last copied one. For Codex the cut is the end of a turn (`TranscriptFileReader.codexTurns`, ADR 0039); a nested fork
  can be cut inside one, and Codex's `turn_aborted` for that, before the fork's first `turn_context`, has no row (ADR 0211).
- `NSTableView` with reused cells, each hosting a SwiftUI row, one pool of cells per kind of row (`RowKind`). A cell keeps its
  views from one prompt, reply or step group to the next, the text view and its TextKit stack above all, so **a row view's state
  must end with its row** (`transcriptRow` in the environment): `@RowHover` instead of `@State` for hover, `.ownedByRow()` for
  what can't be reset from outside (selectable `Text`, a prompt's editor, images), `startRow()` in the AppKit text views
  (selection, focus, hovered code card or token, fade). Every other kind (visuals, questions, next steps, nested Sessions,
  shell cards, …) and the tail rows are made again for each row. Heights are measured at the column width for
  decoded rows; undecoded rows use an estimate that's corrected when they appear: a prompt's or reply's from what it
  shows, which the outline counts once for any width (`RowShape`), a typical height for the rest (ADR 0189). While rows change height, a
  visible row that isn't one of them and is measured already stays put, never the top of one that grows; for rows a scroll has
  just shown, the one on the side it came from (`TranscriptScrollPosition.currentAnchor(changing:shown:)`). While the user scrolls, `TranscriptRowsAhead` measures
  the next 8 rows in that direction, as many as each frame leaves time for, by the display's own clock (`CADisplayLink`, paused once the
  scroll rests for 0.1 s), so a new row only has to be shown. Until it rests, or the transcript is hidden
  (`Coordinator.isScrolling`), the window's cursor rects are off and the action bar that shows stays the one that shows (`HoverState`): rows slide
  by under the pointer. A bar is only its
  room (`HoverBar`) until it first shows, then stays, invisible, while the cell shows the row. The last 8 rows are always
  measured for real: new lines land there while you watch, and an estimate shrank the document for a frame. Expanding a row runs
  `noteHeightOfRows(withIndexesChanged:)` inside an `NSAnimationContext` timed by the spring (instant under
  Reduce Motion).
- **Resizing** (ADR 0159): heights are measured at the *layout* width, the column capped at the readable column
  (`readableWidth` + 48), so a column change above that re-measures nothing, live or not (zoom, tiling, the
  sidebar or the aside card toggled, the card's shift). Below it, a live resize (or a drag on a panel's resize
  edge, which AppKit doesn't count as one: `PanelDrag`, ADR 0157) re-measures only the visible rows, keeping the
  end in place for the whole resize if it was showing, else the top visible row. When it starts, the table is made
  to ask about every row's height (NSTableView otherwise estimates the rows it hasn't asked about and asks about a
  stretch when it first needs it, moving everything after it), and until it ends every other row keeps the height the
  table has (ADR 0161). A change of the transcript's end (lines arriving, a turn starting or ending:
  `rowsChanged`, `EndChange`) removes and inserts only those rows, updates the cells there are in place, since a row's look
  depends on the rows after it, and notes the heights of those and of the last rows; the table keeps every other height.
  Anything else (a rewind, a branch, a change more than 8 rows from the end, a theme, a change during a resize) reloads the
  table, which forgets every height on `reloadData` and estimates again. Both keep what the user reads in place, or the end. A plain reply row (no expanded
  thinking, no unsupported blocks) is its text's height plus a fixed overhead, recorded whenever the sizer measures
  it (everything else in it is one line); its text's height comes from the visible text view's own layout at the new
  width (`ReplyTextCache.heightInView`), so the view has no layout left to do when it gets that width: one TextKit
  layout per visible reply per frame. A view that doesn't get that width wraps its text at its own width again in its
  next layout pass (`ReplyNSTextView.layout`). Other rows go through the SwiftUI sizer: one per kind of row,
  measuring rows without their identity, so its view graph is updated in place, not rebuilt; its reply and prompt
  text views are never filled (`transcriptMeasuring`), and prompts' text is built and measured once per width
  (`PromptTextCache`).
  When the resize ends, or the column changes otherwise, only the rows on screen (and a screen's worth around them)
  are measured at once; every other height stays as an estimate ("stale", `staleHeights`) and is re-measured a few
  milliseconds at a time on later turns of the run loop, nearest the reading position first, keeping it in place; a
  row shown before then is measured when it's shown, its height noted on the next turn with the reading position kept
  in place (ADR 0161). A non-live change is re-measured inside the window's frame
  change, after which the scroll view puts its old clip origin back, so the anchor is restored again once that
  layout pass is done; the aside inset's change that follows keeps the first anchor. The table reads its insets
  itself (and ignores `FloatingInsets.width`), so a resize doesn't re-run its parent's body, and it gives SwiftUI its
  size (`sizeThatFits`) instead of being sized through Auto Layout; its hosting cells fill the cell by frame. It's
  never wider than the readable column with its margins: wider, it's centered by content insets, so a resize there
  moves the clip view's bounds and no row. The insets center it in the clip view's width, which a legacy scroller
  (scroll bars always shown, e.g. with a mouse attached) narrows by its own. Inside the scroll view's tile the table first takes the new frame less the
  old insets, a width it doesn't keep (the Files panel opening beside a wide Session: 776 → 146 → 776 pt), so a column
  change is handled once the tile is done (`TranscriptScrollView.isTiling`, ADR 0159). Reply text is laid out by
  TextKit alone, in a live resize too (ADR 0162). A reply's text view never scrolls the transcript as it's resized
  (`ReplyNSTextView` ignores `scrollToVisible` then): NSTextView keeps its selection, or its insertion point at the
  reply's start, in view, which moved the transcript off its end after the table had put it back.
- **One step group per stretch between agent prose and prompts**, like the official desktop app (ADR 0037).
  Tool calls, thinking-only lines with text and CLI events (a background task finishing, a subagent's hand-back: user
  lines with a non-`human` `origin.kind`) all join the open group; only agent text and real prompts end it.
  The summary lists what happened in order, comma-separated ("Ran 3 commands, fetched a page, finished a
  background command"); thinking and the desktop app's own turn tools (`mcp__ccd_*`) are left out, and a
  group of thinking only reads "Thinking". Thinking without text (the CLI's default, cli-facts.md) gets no step
  at all, like the desktop app (`BlockHead.isEmptyThinking`). **Narration is text** (ADR 0147): on a line with
  `thinkingDisplay: "updates"` a thinking block with text is the agent's narration (cli-facts, "Narration"), so
  the decoder turns it into a `text` block (head and content alike, `RawEnvelope.narrates`): it ends the group
  and shows as prose, like the desktop app. The live stream does the same for a `thinking_delta` with text
  under `thinking_display: "updates"` (`SessionRuntime`). **A failing step (or failed background task) stays in its group**,
  like the desktop app: the collapsed group says how many failed ("1 failed", or "Failed" for one step, in red;
  ADR 0151); expanded, the step shows its error and its result
  starts open (ADR 0043). The Debug panel's "Split out failing steps" gives each one its own red, always
  expanded group instead. Tool results are laid out only when
  expanded (errors start expanded).
- **Group title extras** (ADR 0151): a group that edited exactly one file names it ("Ran 2 commands, edited
  app-routes.ts"; "created" for a Write whose result starts "File created"), and the title is followed by a
  badge ("2 failed" / "Failed" in red, "1 blocked" / "Blocked" in tertiary for auto mode refusals,
  `Interruption.ToolStop.blocked`) and the edits' lines added and removed (`DiffCounts`, a zero side left out),
  all from the decoded steps (`StepContent.added`, `removed`, `created`). No badge while a step runs.
- **Pull request links** (ADR 0153): `pr-link` lines carry the Session's PRs (`EntryMetadata.pullRequest`,
  collected in order by `TranscriptOutlineBuilder.pullRequests`; `TranscriptModel.publish` notes them in
  `PullRequestDirectory`). In reply text (`ReplyTextBuilder.inline`), a link `PullRequests.ref` reads as a PR
  (GitHub `/<owner>/<repo>/pull/<n>`, GitLab `/-/merge_requests/<n>`) gets the PR glyph before it, reads
  "repo#N" when its text is the bare URL, and " · title" after a reference once the directory has a title (from
  GitHub, ADR 0177: `PullRequestsModel` fills the directory, and when a title or state changes it moves
  `titlesVersion`, so the open transcript rebuilds the decoded replies that link a PR, `rowsLinkingPullRequests`).
- **Files changed card** (ADR 0150): `TranscriptModel.turnChanges(for:)` gives the reply group's last row the files
  its Edit, MultiEdit and Write steps changed (steps that didn't fail), in order, with lines added and removed
  (`FileChanges.edits`, the Changes tab's diff). `refresh` decodes the call lines of new edit steps off the main
  actor, after the outline and before the rows show (`ReplyChangedFiles`): a row's height depends on its files, so a card
  that came later would move the text, and the height of every row is asked for when a Session opens. The sum is
  cached per row (dropped with everything else read by offset when the file was replaced, `forgetContent`): a group's files depend on its rows and the rows up to the next prompt, so an update forgets only the rows
  from the first one that changed (and `turnLive` the last group's); a streaming turn doesn't read the groups
  before it again on each update (~9 ms per update with ten such groups on screen). The transcript's last group gets none while its turn is live. Drawn on that row, above the reply's
  action bar; a click goes to `showChanges(focus:)`.
- **Slash commands typed in the TUI** (ADR 0149, cli-facts "Slash commands in the JSONL"): the prompt's text
  reads as the command typed ("/effort xhigh"; `PromptText.clean` → `SlashCommandText.clean`, so titles and
  search get it too). A `<local-command-stdout>` line is no prompt (`isCommandOutput`): it's a
  `.commandOutput` row under the prompt, right-aligned secondary text (4 lines, a click shows all), a boundary
  like a prompt; one that printed nothing has no row.
- **A turn the user stopped reads "Stopped", not as an error** (`Interruption`, ReadModel). The CLI's
  `[Request interrupted by user]` / `… for tool use]` line (`rowSource: "harness"`) is no prompt
  (`isInterruptMarker`; it doesn't count for rewind, forks or the index's prompts) but a quiet `stopped` row.
  A tool result starting "The user doesn't want to proceed with this tool use." is the CLI's text to the
  model, not a failure: the step shows "Stopped" (it says "stopped while running") or "Declined" (refused
  before it ran; only what the user said after "the user said:" is shown), never the red CLI text. The
  outline still marks it `isError`; `TranscriptModel` reads the result text when the row is shown.
- CLI events are never the user's prompts (`isRealPrompt` requires `origin.kind` missing or `human` and
  `promptSource` other than `system`), so they don't appear as bubbles, titles or prompt history.
  Migration `v6-cli-events-not-prompts` re-reads every Session once to rebuild the stored prompts.
- `<system-reminder>…</system-reminder>` spans a client adds to a prompt (cli-facts, "System reminders in
  prompts") are left out of its text everywhere: bubble, title, search. A line of reminders only is not a prompt.
- `<pasted_content id="…">` tags around pasted text (cli-facts, "Pasted content in prompts") are dropped; the
  text stays.
- Quotes in front of a prompt (`<!-- reply N -->` / `<!-- attach -->` and `> ` lines; cli-facts, "Quotes in
  prompts") are split off by `PromptQuotes` and drawn apart from the message (ADR 0110). An `attach` marker can
  name its source (`<!-- attach: /abs/path:L17 -->`, code attached as context; `PromptQuotes.Location`), shown on
  the Excerpt card, which then opens the line (ADR 0117). Titles, prompt search
  and history keep only the message. Anything that doesn't match exactly stays text.
- Code comments after them (``In `path` at line N:``, the line in a fenced block, the note; cli-facts, "Code
  comments in prompts") are split off by `PromptComments` and drawn as cards in the bubble (`SentCommentCard`;
  ADR 0114). Titles, prompt search and history keep the message, or the notes when there's none. A note
  ends at its first blank line; the app writes notes without blank lines.
- Markdown via `swift-markdown`: paragraphs, headings, code blocks, lists, quotes, tables and inline styles,
  parsed into `MarkdownBlock`s. A reply is drawn as one selectable AppKit text (`ReplyTextView`, ADR 0082),
  built and measured by `ReplyTextCache` without a view, so row heights stay cheap. Cards (code, tables), chips,
  quote bars and rules are drawn by `ReplyLayoutManager` from attributes; a code card's padding and label are its
  first line's spacing before it, which `ReplyTypesetter` keeps when the reply starts with the code (TextKit gives the
  text's first paragraph none), and heights are measured to the used rect's bottom. A streaming reply only grows,
  and an update costs what changed, not the reply's length. `StreamingMarkdown` parses its text once per update,
  and only from the last top-level block that starts before the text's last line: that line isn't finished and can
  still join the block above it (a table's next row, a paragraph's next line), while every line before it is final
  (`MarkdownBlocks.parseTracked`; a text that may hold a link reference definition, which reaches back, is parsed
  whole). It keeps the blocks above and reuses equal ones, so comparisons are pointer checks. `ReplyTextCache` builds
  a streaming text on the previous one from their last shared block (`ReplyTextBuilder.build(resuming:from:)`; a
  block's last paragraph changes with the block after it), and the measuring layouts (one per width) and the text
  view edit only from the changed paragraph on (`ReplyTextCache.replaceText`), without comparing the start they're
  known to share (`Document.kept(over:)`), so each update lays out its end, not the whole reply. A
  transcript row's text is cached by the row (Session, offset, line count: `replyTextRow`), so a row decoded
  again after leaving the 200-row decoded cache doesn't compare its blocks with the cached copy's. Every
  character carries its block's index, so Copy rebuilds the selection as HTML and Markdown (`ReplyClipboard`, ADR 0083).
- A streaming reply's text reaches the in-flight rows at most every 100 ms (ADR 0163): `SessionRuntime` holds text
  and thinking deltas back (`publishInterval`), publishing the first after a quiet stretch at once and the ones after
  it together; any other event (a block's start or end, the message's end, an approval request, the result, a
  reconcile) publishes what was held back first. Each update re-parses, rebuilds, measures and redraws the row: per delta (~28 a second) that
  was a third of a core.
- Streaming text is paced and fades in (ADR 0138), in the view only: the in-flight rows hold the whole received
  text, and rows grow as it arrives. `ReplyFade` cuts each change's new characters into groups (3 characters, at
  most 15 groups per change) and gives each a start, spread over the time the text takes to arrive (its rate
  measured as it goes) and never more than 0.2 s behind it. `ReplyNSTextView` masks its layer: an opaque part
  over the settled text, and a layer per group whose opacity Core Animation springs from 0 to 1 from the
  group's start (the theme spring, up to its first crossing). A group starting a line takes the gutter and a
  line's last group runs to the edge, so list markers, chips and cards fade in with their text. The app moves the
  mask's rects only when the text changes or the view resizes; the mask goes when the last group is done. The row
  that draws the text next (the JSONL row replacing the in-flight one) takes over the fade by text prefix
  (`ReplyFadeHandoff`), so nothing pops at the swap. Under Reduce Motion there's neither: text shows as it
  arrives.
- Visuals (ADR 0053): a `mcp__visualize__show_widget` call closes the step group and becomes a `.visual` row,
  drawn by `VisualRow` in a sandboxed `WKWebView` (SVG sized by its viewBox, HTML by the height it reports).
- Goals (ADR 0226): the command is a prompt, once (in Codex's file `thread_goal_updated` stands for it), and each further turn a `.goalTurn` row, with Claude Code's
  reason why the goal isn't met yet. The app's `/goal clear` and what `/goal` prints have no row. How a goal ended is the app's record, shown under the last row before it.
- Task lists (ADR 0104, 0105): a call that changes the Task list (`mcp__ccd_turn__update_plan`, `TodoWrite`,
  `TaskCreate`, `TaskUpdate`; cli-facts, "Task lists") closes the step group and becomes a `.taskList` row;
  calls one after another share it. The outline keeps every such call (`taskListCalls`); a row's list is them
  folded up to its last call (`TaskLists.fold`), which `TranscriptModel` remembers per call whose result has
  arrived, so the next row folds on from there. Like the desktop app, only one list shows: the newest row
  (`isLatest`), when it's in the last turn and that turn is running (`turnLive`, `AttentionStore.isTurnLive`: working, or waiting for an approval or question mid-turn; not a turn that
  ended blocked, ADR 0144). Every other Task list row is left out of the published rows, and the list goes
  once the turn ends; step groups that only a left-out list split are joined into one. A failed call changes nothing. While one streams in, the tool call isn't shown as a step.
- Nested Sessions (ADR 0205): a `start_session` call is a row of its own (`TranscriptRow.nestedSession`); what it shows
  comes from the app's record of the call (`NestedCard`, by `tool_use` ID), not from the JSONL. A user line starting with
  `<nested-sessions-event>` is a CLI-event step, not a prompt (`NestedSessions.isNote`). A prompt in the brief's format
  (`NestedBrief`) shows as "Started by Claude from <parent>" (or "by Codex") over the task; the title index keeps only the task. One in
  `NestedMessage`'s format shows as "Message from Claude in <parent>" (ADR 0206).
  In a nested fork (ADR 0211) the copied `start_session` calls are plain titles, "Forked from" isn't shown, and the brief is
  looked for in the rows (`briefRow`): its caption, "Forked by Claude from", marks where the copy ends.
- Next steps (ADR 0143): the desktop app's `wrap_up` and our own (`NextSteps.toolNames`: `mcp__ccd_turn__wrap_up`,
  `AppToolNames.wrapUp`, ADR 0142; ours gives `answers` as plain labels, and has the same name in a Codex file) closes the step group and becomes a
  `.nextStep` row, not a step. **An earlier turn's** (before the last prompt) stays in its place as a collapsed
  row (ADR 0143): its question (or "Recap") as the title, opening to the recap and the answers offered as a
  plain list; one that draws no card leaves no row (`drawsNextStep`, decoded once per row). The last turn's is
  taken out of its place (the step groups around
  it are joined, as around a left-out Task list) and shows only the last turn's last one, at the end of the
  transcript, once the turn is over (not while `turnLive`), and only if `NextSteps.card` draws one (a question
  or answers; a result starting "Not shown" or an error draws none), decoding it fresh since its result can
  arrive later. It stands outside the reply group (`groupEnd` skips it), so the reply's bar stays on the prose.
- Group titles (ADR 0107): a group with one visible step, a finished tool call with a `description`, reads as
  that description in the finished form ("Pulled master, temporarily stashing local edits"; `ActivityPhrase`),
  or as written when the call failed, was stopped or doesn't start with a known verb. Other groups keep the
  summary ("Ran 2 commands, ran a skill").
- Answered questions (ADR 0107): an `AskUserQuestion` call closes the step group and becomes a `.question` row:
  each question with the answer given (`toolUseResult.answers`, else read from the result text), "Skipped" for
  one left out, "Not answered" when none was. While its answer is pending in a running turn the row is left
  out: the live question card asks instead. A streaming question call isn't shown as a step.
- The running step (ADR 0105): while a turn runs, the last step group's last tool call without a result
  (`runningStep(of:)`) makes the group read as that step: its own `description` input in the running form
  ("Switching to master and pulling…", `ActivityPhrase`, ADR 0106; as written when its first word isn't a
  known verb), else the summary, a slow
  shine over the title (ADR 0155), and the time since the call's line was written ("1m 44s").
  A tool call still streaming in shines with its summary, or "Working" before its name arrives.
  The last step group shines without a timer while the turn runs and nothing streams after it (ADR 0155):
  Claude is thinking or writing a call that will join it.
  The streaming reply is drawn in the rows its lines will make (`InFlightRowView.parts`): thinking and tool
  calls between two texts are one step group, as the read model groups them, so the lines landing never merge
  two rows into one. Thinking with no text gets no step there either, as its line gets none (a "Thinking" run that
  vanished at the swap made the transcript shrink).
- Compaction: a `system/compact_boundary` entry renders as a marker (trigger, pre-tokens). The following
  `isCompactSummary` user entry is collapsed.
- Not in M1a yet: tool results offloaded to `<session>/tool-results/*.txt`, and subagent transcripts
  (`<session>/subagents/*.jsonl`) on expand.

**Memory finding (2026-11-27):** scanning a file without an autorelease pool per chunk kept ~38 MB of
autoreleased Foundation objects alive for a 34 MB transcript. `LineScanner` drains a pool per 64 KB chunk.
With that, opening this machine's largest transcript (34 MB, 2,112 decoded lines, 543 rows) leaves the
app at 40 MB `phys_footprint` (Release).

### Shell rows (ADR 0068)

A user line whose text is only `<bash-input>` / `<bash-stdout>` / `<bash-stderr>` blocks (the TUI's `!`) is a
`.shell` row, not a prompt; the TUI's output line joins the input line before it. A prompt that starts with
such blocks (the app's attached commands) stays a `.prompt` row and renders them as shell cards above the
bubble (`ShellBlocks.split`). Both count as prompts when matching a sent message (`isPromptLike`).

## Last seen

`lastSeenOffset` advances when the transcript's end is on screen in the key window. The Catch-up card that read
`[lastSeenOffset, end)` is gone (ADR 0122, superseding 0017); the offset is still recorded but nothing reads it.

## Context meter (M2 step 23)

Code: `ContextUsage`, `ContextWindows` (ReadModel), `ContextMeterView` (AppUI, component `contextMeter`), and
the Context row of the Usage card (`UsageRowsView`, ADR 0057) beside the transcript: "Context 1M" with the
share used; a click opens the `/context` breakdown (ADR 0058).

- A transcript that says both numbers itself (Codex's `token_count`, codex-facts) is taken at its word: `EntryMetadata.contextFill`, stored in
  `session.contextTokens` and `contextWindow`. Its count includes the last reply. The next two points are for Claude Code, whose JSONL doesn't.
- Tokens in context = `input_tokens + cache_read_input_tokens + cache_creation_input_tokens` of the last
  main-thread assistant line (stored in `session.lastUsageJSON`). Sidechain lines and `<synthetic>` lines
  (zero usage) are skipped by the indexer.
- The window: a `[1m]` model suffix means 1M; else a window learned from a headless `result` event
  (`model_usage_since_last_result[model].contextWindow`, kept in the app's defaults by model id); else the
  observed windows of known models (opus-5-5, haiku-5-5: 1M); else 200k, marked "assumed". A context above
  the window found means 1M, also "assumed".
- Markers: a tick at each compaction's tokens before it, on its outline row: `compact_boundary`'s `preTokens`, or Codex's last count before the
  `compacted` line. The bar is amber from 60% and red from 85% (`UsageLevel`).
- The bar under the field opens the breakdown only where the harness has one (`HarnessFeatures.contextReport`); else it's plain text with a tooltip.
- It changes only when a reply lands in the JSONL; it has no animation of its own.

## Usage, plan usage and the environment card (ADR 0103; were Session details, ADR 0091)

Code: `CacheTimerButton`, `UsagePopover`, `EnvironmentCard` (AppUI, `TopBar.swift`), `PlanUsageCard`,
`ContextBar` (`SessionControls.swift`), `PlanLimits` (Runners).

- The Session bar's cache timer is `CacheWarmth` of the selected Session; it opens Usage: context (click: the
  breakdown), the prompt cache's time left, Remote Control. It redraws only when what it shows changes
  (`CacheClock.Schedule`): a ring step (1/12, like the sidebar's Cache ring), the minute, and each second of the
  last minute; a cold cache shows "–" and costs nothing. A finite `TimelineSchedule` must end on a far-future entry
  (`.distantFuture`): SwiftUI never delivers the last entry and polls for it every frame.
- Plan usage (the sidebar's bottom): a line per window of the plan, one reading per login (`UsageStore.limits` by `AccountKey`, saved as
  `planLimitsByAccount`). The card shows the login the selected Session runs under, else the one a new Session would (`planUsageKey`, ADR 0227).
  - Readings come from any of the login's Sessions (`RunnerEvent.planLimits`: Claude Code's `rate_limit_event`, Codex's update after each model call
    and a read at its start), the text of a `/usage` the user ran (`UsageStore.ask`: for the login it was asked for, ADR 0232), or the refresh button in the hover card (`PlanUsageDetails`, ADR 0207), shown only
    while the reading is stale (`HarnessDriver.readPlanLimits`: a one-off `claude -p /usage`, or Codex's own request; no model call).
  - The newest wins (`PlanLimits.following`). A partial one keeps the windows it doesn't name; one of another `owner` replaces everything.
  - A window whose reset has passed shows "—". The pace mark is `1 − (resetsAt − now) / length`.
  - From 85% a running goal's pill names the limit closest to its end (`LimitReading.warning`).
- The environment card's branch is `session.gitBranch` (the first prompt's; before it, the draft's branch picker); "worktree" when the cwd is one of
  the app's worktrees.
- Mode and effort under the field, while no process runs: `session.permissionMode` (the latest main-thread
  `user` or `permission-mode` line's `permissionMode`) and `session.effort` (the latest main `assistant` line's
  `effort`), migration `v13-mode-and-effort` (no re-read: older rows fill in as they change).

## Cache ring (M2 step 24)

Code: `CacheWarmth` (ReadModel), `CacheRingDot` (AppUI, around the dot in sidebar rows).

- Warmth = time since the last main-thread API response (`session.lastResponseAt`, migration
  `v3-last-response`; any response refreshes the TTL, reads included) against the TTL of the most recent
  cache write (`cacheTTL`: 5 min or 1 h; 5 min when unknown). Existing rows were backfilled from
  `lastCacheWriteAt` until their file changes.
- The ring shows the TTL left in steps of 1/12, redrawn only when the step or the minute changes
  (`CacheClock.Schedule`), with no animation, and disappears when cold. The tooltip says it's an estimate and gives the hit ratio of the last call
  (cache read / tokens in context).

## Changes (the Changes tab's Session list, ADRs 0145, 0196)

For the open Session nothing goes through the file twice: the outline notes where the edits are and which failed as it reads
(`TranscriptOutlineBuilder.edits`), and only those lines are decoded (`TranscriptModel.editLines`). Without an outline, or
for another file, `FileChanges.read` reads the metadata itself.

Code: `FileChanges`, `FileChange`, `FileEdit`, `LineDiff` (ReadModel); shown by the Changes tab
([files](files.md), "Changes"), which places the edits in the files (`LineChanges`, AppUI).

- Built from the transcript alone: a metadata pass finds main-thread assistant lines with `Edit`,
  `MultiEdit` or `Write` calls and failed tool results; only those lines are fully decoded.
- One `FileEdit` per change, grouped by file in first-seen order. Edits are a line diff of `old_string` →
  `new_string` (`CollectionDifference`). A `Write` counts its whole content as added (the earlier content isn't in
  the JSONL; `file-history-*` could add it later). A failed call is kept, marked failed, and not counted.
- Read (`AppModel.loadChanges`) when a Session opens and after each turn (the environment card's count), and
  while the Changes tab shows the Session list, half a second after the transcript stops growing.
- The changes sheet (ADR 0095, its `DiffTable` and ADR 0071's line numbers) was replaced by the Files panel's
  Session list (ADR 0145).

## Pull requests (ADR 0177)

A Session's pull requests, for the sidebar's badge and list, reply link titles and `get_status` (ADR 0178:
unresolved review threads and why it left the merge queue are only for the tool). `refreshNow` reads the index back
before it returns, so its caller sees the new answers.

- **Indexed from the JSONL:** `SessionIndexer.collectPullRequests` reads the Session's *own* lines (a desktop fork's
  copies keep the parent's `sessionId`): `pr-link` lines become `session_pr` rows with `source = 'link'`, and each
  distinct `gitBranch` (not `HEAD`) goes into `session.branches`, first seen first. `prOffset` says how far that's
  read; `consumeDirty` also picks rows with `prOffset < readOffset` and reads from there, applying nothing else to
  lines before `readOffset`. A rewritten file drops its `link` rows. `SessionIndexStore.sessionPullRequests` leaves
  out a `link` an older member of the fork family has at the same `seenAt` (a CLI fork's copy).
- **Codex** (ADR 0177) has no `pr-link` lines: `CodexDecoder` reads a `link` from a successful `gh pr create`
  (`PullRequests.created`). Its file names only the thread's first branch, so `AppModel.noteBranch` adds the one checked out in the
  Session's folder at a turn's end and in `get_status` (`SessionIndexStore.noteBranch`).
- **From GitHub:** `PullRequestsModel` (AppUI) asks the Git module's `GitHubClient` and stores the answers in
  `pull_request` (url, state, fetchedAt, the `PullRequestStatus` JSON). An unchanged answer only moves `fetchedAt`,
  which the Sessions' query doesn't read, so its observation doesn't run again. PRs found by a branch become
  `session_pr` rows with `source = 'branch'` (`bindBranchPullRequests`); a later `pr-link` turns one into `link`.
- **Branch lookups:** for each Session (active in 14 days, or the one whose turn ended), its branches × its folder's
  `origin` (`GitRepo.remoteURL`, read from the config file) and the repositories of its linked PRs. A found PR
  belongs to the Session when its head repository is the one asked or the `origin`, and it wasn't closed before the
  Session began (`PullRequestsModel.belongs`). The repository's default branch is remembered and not asked again.
- **When:** the app becoming active (if the last refresh is over 3 minutes old), a turn's end (`onResult`), a new
  PR without an answer (once, a second after it shows up), and `get_status`. Only open or unanswered PRs are asked;
  on activation, not those answered in the last 2 minutes; a branch at most every 30 minutes unless its Session
  just ended a turn. One refresh at a time; requests made meanwhile merge into the next.

## Live tail

FSEvents on every Account's `projects` folder (file-level events, coalesced, one stream) covers Sessions running in our Runners and
in plain terminals alike. The open Session's file is also watched with a `DispatchSource` (vnode: write,
extend, delete, rename; reopened after a rewrite) for low latency. A change that arrives while a refresh is
running queues one more refresh, so no append is lost.

**Working** (step 7, `ActivityMonitor` in AppUI): a Session is working when its live process in
an Account's `sessions/<pid>.json` (`~/.claude/sessions` for the Default Account) reports `status: busy` (pid alive, start time matching), or its transcript
grew in the last 10 s. Nothing runs on a timer (ADR 0173). The registry folder is watched with FSEvents and re-read
only when it changes; each live pid has a process exit source (kqueue), so a process that dies without removing its
file (a crash) drops at once. `writing` holds the Sessions that wrote in the last 10 s and changes only when one
starts or stops, so a stream of appends re-renders nothing; a one-shot timer at the earliest write's end takes it out.
A harness whose driver can tell reports its working Sessions instead (`HarnessDriver.startWatching`, `ActivityMonitor.reported`), and its
transcripts' writes don't count (`writesMeanWork`).
**Codex** (ADR 0231): a thread is working when the latest start or end line in its file is a start (`CodexTurnTail`), its lock file isn't newer
than that line, and a live process has the lock file open. `CodexWatcher` reads a file back from its end once, then only what's added. It asks who
has the lock (`ProcessTable.holders`, about 125 ms, on its own queue) once per lock file, when a turn is open, and watches that process's exit. An
ended turn counts for 1 s more, so a goal's turns are one stretch of work. `codex exec`, subagents and reviewers aren't looked at.
These file signals only count for Sessions without a process of this app (headless or embedded terminal):
for those the process says exactly when a turn ends, and the CLI keeps appending to the JSONL for a few
seconds after it, and again when it exits (the idle timeout's shutdown appends `cost-state` and friends,
cli-facts.md). `ActivityMonitor.ownProcesses` names the app's processes, running or ended less than `ownExitGrace`
(8 s) ago (a Runner's `lastActivity` is its exit time); their writes are ignored, and they never land in "finished".
The badge, notifications, sounds and the stored `needsYou` set are updated whenever a signal they read changes
(Observation) and when the app becomes active or not; views that only show who needs you read `needsYou`. The same
update writes each Session's state for its sidebar row (`shownState`), only when it changed, and has the list sorted
again: a turn that starts or ends draws one row, not all of them. A turn
that ends while its Session is selected in the active app counts as reviewed, so it doesn't turn "done, not
reviewed" when you look away.
Note: in the interactive TUI, a message's prose lands in the JSONL only when its tool call finishes (see
[cli-facts](cli-facts.md)), so a terminal Session's tail can lag by the duration of a tool call.
