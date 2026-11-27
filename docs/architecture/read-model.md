# Read model

Modules: `ReadModel` (files → entries) and `SessionIndex` (entries → SQLite). ADRs:
[0002](../decisions/0002-jsonl-is-the-read-model.md), [0003](../decisions/0003-viewing-spawns-zero-processes.md),
[0004](../decisions/0004-sqlite-index-offsets-fts5.md), [0017](../decisions/0017-deterministic-catch-up-card.md).
File format facts: [cli-facts](cli-facts.md).

## Rules

1. Never write anything under `~/.claude`. Open files read-only.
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

## Offsets

Per Session the index stores:

| Field | Meaning |
|---|---|
| `readOffset` | How far the index has consumed the file |
| `lastSeenOffset` | Where the user last looked (feeds the Catch-up card) |
| `size`, `inode`, `mtime` | For change and rewrite detection |

- On an FSEvents change for a file: if `inode` changed or `size < readOffset`, **rescan** (reset offsets to
  0, keep `lastSeenOffset` clamped). Otherwise read only `[readOffset, size)`.
- Sessions that aren't on screen are only **marked dirty** (size and mtime updated). Their new bytes are
  consumed when they're opened or when a cheap metadata pass runs on idle.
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

The index is derived and safe to delete, except for the Workspace tables and `lastSeenOffset`, which only
exist here. GRDB migrations are versioned from day one; a shipped migration is never edited.

## Indexing flow (`SessionIndexer`)

1. **`scan()`** stats every `<folder>/<id>.jsonl` (subagent files are skipped). New files get a **quick
   pass**: head (up to the first real prompt) plus a 64 KB tail read. The row is usable in the sidebar but
   stays `dirty` with `readOffset = 0`. Changed files are only marked dirty; rewritten files are reset;
   deleted files are removed. Unchanged files are not opened. `mtime` is compared at millisecond precision.
2. **`consume(id)`** reads `[readOffset, size)` at the metadata level and folds it into the row (prompts
   into FTS5, titles with the latest winning, activity, usage, entrypoints, unsupported rows). It runs when
   a Session opens, and **`consumeDirty()`** runs it for everything else on idle, newest first.
3. **`ProjectsWatcher`** (FSEvents, file-level, coalesced) feeds `filesChanged(_:)`, which does step 1 for
   just those paths.

Measured on this machine's corpus (1,248 files, release build, 2026-11-27): quick pass 1.6 s, full
metadata pass 3.3 s, warm `scan()` 0.05 s, 0 unsupported lines. Re-run with
`INDEX_REAL_CORPUS=<db path> swift test -c release --filter RealCorpusBenchmark`.

## Transcript display

- `NSTableView` with cell reuse via `NSViewRepresentable`. Rows are built from entries decoded on demand
  around the visible range, not for the whole file.
- Tool-call runs collapse into one step. Errors never collapse. Tool results are collapsed and laid out only
  when expanded. Large results offloaded to `<session>/tool-results/*.txt` load only on expand.
- Compaction: a `system/compact_boundary` entry renders as a marker (trigger, pre-tokens). The following
  `isCompactSummary` user entry is collapsed.
- Subagent transcripts (`<session>/subagents/*.jsonl`) are read only when the user expands that step.

## Catch-up card

Built when a Session opens by reading `[lastSeenOffset, end)`: files changed (Edit/Write tool inputs),
commands run with pass/fail (Bash tool results, exit status), and the last assistant question or
conclusion. It's deterministic: no model call, and the same bytes always give the same card.

## Live tail

FSEvents on `~/.claude/projects` (file-level events, coalesced) covers Sessions running in our Runners and
in plain terminals alike. The open Session's file is also watched with a `DispatchSource` for low latency.
