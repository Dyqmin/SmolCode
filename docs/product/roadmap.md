# Roadmap

Status: **Milestone 2 built, pending review** (2026-11-27): steps 23–33 done, after M1 and the design pass. Open decisions are in the review notes. Requirements per area are in
[requirements](requirements.md). Deviations found while building are collected in [review notes](review-notes.md).

## Milestone 1: viewer, terminal Runner, lifecycle

**Goal:** a daily-driver replacement for the Claude Code desktop app on a subscription. You can browse
everything with zero processes, work in a native text box with streaming replies and inline approvals
(headless), drop into an embedded terminal when needed, and see what needs you. Every process the app starts
is accounted for.

**Exit criteria**

1. Launching with 1,000+ indexed Sessions starts **zero** `claude` processes. Browsing any number of
   Sessions, Workspaces and transcripts starts none.
2. Cold index of this machine's corpus (~1,250 files, ~900 MB) in the background without blocking the UI.
   A warm launch only stats files.
3. App `phys_footprint` stays within the budget set from the measured baseline (target ~80 MB normal,
   ~150 MB with terminals), enforced by `XCTMemoryMetric` tests.
4. From the native composer: start a new Session, resume one, stream a reply, approve a tool call inline,
   interrupt, and idle-timeout. Nothing renders twice.
5. "Open in terminal" switches the same Session to the terminal Strategy and back between turns. Built-ins
   run there via terminal fallback.
6. A spawn/kill cycle test leaves zero processes carrying the Marker. Killing the app with `kill -9` and
   relaunching reaps every orphan.
7. The default UI is rendered from a Layout file, and editing it hot-reloads.
8. Skills and custom commands appear in the Picker and become Chips.
9. `scripts/check-docs` passes, and every doc listed in the touched ADRs' `affects` is current.

### Step 0: decisions, checks and baselines (before code)

- Decided: ADR 0022 (macOS 26), 0024 (module layout), 0029 (needs-you via a PermissionRequest hook for terminal Sessions),
  0026 (subscription only), 0027 (headless main, native composer, terminal second).
- Headless checks (ADR 0027), each recorded in [cli-facts](../architecture/cli-facts.md):
  - Billing: ❔ a $0.34 headless burst didn't move the plan's 5-hour utilization (0.07) and never used
    overage. Headless `/usage` says "You are currently using your subscription to power your Claude Code
    usage" (M2 step 32). Remaining: the account owner checks the usage page for any extra-usage charge.
  - ✅ One `-p` process with stdin kept open serves several turns. Interrupt uses the control message
    (SIGINT kills the process). ADR 0028.
  - ✅ Approvals, AskUserQuestion and plan mode over the control channel (`--permission-prompt-tool stdio`).
    ADR 0028.
  - ✅ JSONL timing: assistant lines land when the whole API message is done; prompts and tool results
    right away.
  - ✅ Strategy switching headless → terminal → headless on one Session, with a per-turn `entrypoint`.
- ✅ Hook spike for terminal Sessions: `PermissionRequest` fires immediately, `Notification` 5–10 s later
  (ADR 0029 supersedes 0025).
- ✅ Empty-window baseline: 29 MB `phys_footprint`. Caps are in [principles](principles.md).
- ✅ Fixture corpus: `scripts/make-fixtures` generates a synthetic `~/.claude` tree (every entry type, split
  assistant messages, compaction, relocation, errors, unknown and malformed lines, a partial last line, a
  rewritten file, subagents, the sessions registry, commands/skills/plugins) and headless stream recordings,
  exposed to tests by the `TestFixtures` target. `--large <path>` writes a ~50 MB transcript on demand. No real
  user data.

### M1a: viewer (zero processes)

| # | Work | Module | Done when |
|---|---|---|---|
| 1 ✅ | Streaming line reader: offsets, partial last line, `api-request*` prefix skip, metadata vs full decode, lenient `TranscriptEntry` | ReadModel | Fixture tests pass; a 50 MB file reads in bounded memory |
| 2 ✅ | GRDB schema and migrations, session scan, incremental update, rewrite detection, tail read for titles, FTS5 prompts, FSEvents watcher with dirty marking | SessionIndex | Index test over fixtures; warm launch only stats files |
| 3 ✅ | Component registry, Layout schema v1, default Layout JSON, hot reload, theme tokens, the spring with the Reduce Motion path | Layouts, AppUI | The app shell renders from JSON; a bad Layout shows a placeholder, not a crash |
| 4 ✅ | Workspaces: model, auto-assignment by cwd, Unsorted, `relocated` handling, sidebar, Workspace switcher (first Picker use) | SessionIndex, AppUI | Assignment tests (ancestor match, ambiguity → Unsorted, manual sticks) |
| 5 ✅ | Transcript: `NSTableView` with reuse, grouping by `message.id`, collapsed tool runs (errors never collapse), Markdown, compaction markers, unsupported rows in the debug view | AppUI | Scrolling a 34 MB transcript stays within budget |
| 6 ✅ | Catch-up card and `lastSeenOffset` | ReadModel, AppUI | Deterministic output on fixtures |
| 7 ✅ | Live tail of terminal-started Sessions; "working" state from JSONL activity plus `~/.claude/sessions/*.json` | ReadModel, AppUI | A Session running in Terminal.app updates live |

### M1b: headless Runner, composer, lifecycle

| # | Work | Module | Done when |
|---|---|---|---|
| 8 ✅ | Spawn wrapper (`posix_spawn` + SETPGROUP), Marker, Ledger, SIGTERM → SIGKILL shutdown | Processes | Tests with a fake `claude` script that forks grandchildren |
| 9 ✅ | Audit (`sysctl` + `KERN_PROCARGS2`) and reaper on launch with a start-time check | Processes | A crash test leaves no orphans |
| 10 ✅ | `HeadlessRunner`: stream-json in/out, `--session-id` for new Sessions, one process across turns, interrupt, `RunnerState` from stream events | Runners | Tests against recorded streams |
| 11 ✅ | In-flight rows: streaming deltas rendered ephemerally, replaced by the JSONL entry with the same `uuid`; anchored scroll | AppUI | Never renders twice (fixture test) |
| 12 ✅ | Native composer (Mac text field) as the main input, Enter sends, Esc interrupts | AppUI | Spell check and dictation work; send/interrupt UI tests |
| 13 ✅ | Native approvals, questions and plan approval over the control channel (ADR 0028): inline cards (once / this session / always) showing the command, files and reason; AskUserQuestion answers; ExitPlanMode | Runners, AppUI | Each round trip works without a modal |
| 14 ✅ | Session lock (`flock` + sessions registry check), idle timeout (5 min), concurrency limit (4, LRU idle) | Runners | Policy tests with an injected clock; a Session running in a terminal opens view-only |
| 15 ✅ | Attention states: dots (shape + color), tooltip, header, accessibility label, stable ordering, next-needs-you shortcut, badge and notification for "needs you" only; billing-path label per Session | AppUI | VoiceOver reads the state; nothing pulses |

### M1c: terminal Strategy, commands, diagnostics

| # | Work | Module | Done when |
|---|---|---|---|
| 16 ✅ | `forkpty` spawn and `EmbeddedTerminalRunner`: Runner-owned SwiftTerm view, capped scrollback, ⌘ vs Ctrl/Esc key routing, needs-you hooks (ADR 0029) | Processes, Runners, AppUI | Toggling transcript ↔ terminal keeps scrollback |
| 17 ✅ | Strategy switching between turns ("Open in terminal" and back) with a launching state; setting for terminal as the default | Runners, AppUI | The same Session continues across both Strategies |
| 18 ✅ | Discovery of custom commands, skills and plugins (user + project), front matter, FSEvents refresh | CommandSystem | Tests over a fixture `~/.claude` tree |
| 19 ✅ | Picker for `/` (start of message only, literal-text escape rules, layered Esc/Enter, ranking) and the Chip (leading view, hint placeholder, backspace back to text, serialization) | AppUI | UI tests for each escape rule |
| 20 ✅ | Built-ins: the init event's `slash_commands` run headless; the rest are `terminalFallback` (switch to terminal, run when idle) | CommandSystem, Runners | `/doctor` from the composer opens the terminal and runs |
| 21 ✅ | Debug view: app footprint, process groups (age, footprint), Ledger, last audit, unsupported rows | Diagnostics, AppUI | |
| 22 ✅ | Memory test suite: launch, huge transcript, Workspace switch, spawn/kill cycles | MemoryTests | Runs in CI with the agreed caps |

Order: M1a first (it's useful on its own and proves principle 1), then M1b, then M1c. Memory tests start in
step 3 and grow with each step instead of arriving at the end.

New dependencies in M1: `swift-markdown` (step 5). SwiftTreeSitter waits for M2.

## Milestone 2: native chrome

Per-Session MCP (`--mcp-config` + `--strict-mcp-config`), prompt history (Ctrl+R), the breadcrumb jump bar,
custom Sections with drag and drop, the diff view, the context meter and Cache ring, tree-sitter
highlighting, and the first native ports of built-ins (`/context`, `/usage`, `/model`, `/compact`).

**Exit criteria**

1. Every Session shows how full its context is and how warm its cache is, from the JSONL alone (zero
   processes), with compaction points visible on the meter.
2. Every file a Session changed opens as a diff, from the transcript and from the Catch-up card.
3. Code blocks and diffs are highlighted with tree-sitter, within the memory budget.
4. The breadcrumb, Ctrl+R history and the Workspace switcher all use the one Picker.
5. Custom Sections hold Sessions dragged into them, and leaving a Workspace offers to stop its idle
   processes.
6. `/model`, `/compact`, `/context` and `/usage` work without the terminal.
7. The memory suite covers the new views; `scripts/check-docs` passes.

### M2a: reading (zero processes)

| # | Work | Module | Done when |
|---|---|---|---|
| 23 ✅ | Context meter: tokens in context (last usage: input + cache read + cache write) against the model's window (model → window table, learned from stream results), compaction markers | ReadModel, AppUI | Fixture tests for the numbers; the meter shows in the composer |
| 24 ✅ | Cache ring around the Attention dot: time since the last cache write against its TTL (5 min or 1 h from `cache_creation`), stepped every few seconds, hit ratio in the tooltip | ReadModel, AppUI | Clock-injected tests; never animates smoothly |
| 25 ✅ | Diff view: per-file diffs from `Edit`/`MultiEdit`/`Write` inputs (and `file-history-*` where they help), opened from tool rows and the Catch-up card | ReadModel, AppUI | Fixture tests for diff assembly; a diff opens from both places |
| 26 ✅ | Syntax highlighting with SwiftTreeSitter for code blocks and diffs (a starter set of grammars) | AppUI | Unknown languages stay plain; memory test with a large highlighted file |

### M2b: navigation

| # | Work | Module | Done when |
|---|---|---|---|
| 27 ✅ | Breadcrumb jump bar `Workspace › Section › Session` in the toolbar; each segment opens the Picker; count of Sessions needing you elsewhere | AppUI | Keyboard-only navigation works |
| 28 ✅ | Prompt history (Ctrl+R): FTS5 search in the Picker, filter by project, Tab inserts, Enter jumps, a restored command becomes its Chip | SessionIndex, AppUI | Search tests over fixtures |
| 29 ✅ | Custom Sections and drag and drop between Sections | SessionIndex, AppUI | A dragged Session stays where it was put (manual assignment) |
| 30 ✅ | Leaving a Workspace offers to stop its idle processes | AppUI, Runners | Nothing stops without the user's yes |

### M2c: running and built-ins

| # | Work | Module | Done when |
|---|---|---|---|
| 31 ✅ | Per-Session MCP: `--mcp-config` + `--strict-mcp-config` from a chosen set of servers | Runners, AppUI | Probe-verified with `--no-session-persistence` |
| 32 ✅ | Native built-ins: `/model` and `/compact` as intents, `/context` and `/usage` as native views | CommandSystem, Runners, AppUI | Each works headless; facts recorded in cli-facts |
| 33 ✅ | Memory tests for the diff view, highlighting and the meters | MemoryTests | Within the caps |

Order: M2a first (it's all reading), then M2b, then M2c. New dependency in M2: SwiftTreeSitter (step 26).

## Later (deferred, ADR 0021)

- ~~Several Claude accounts side by side (company and private), without logging out and in again~~: done
  per Workspace as Accounts (ADR 0109, 2026-12-03)
- Task queue
- One-click worktrees (partly done: a new Session can start in a new worktree, ADR 0060, and the
  app's worktrees are listed and removable, ADR 0061; worktrees for existing Sessions remain)
- Per-repo done-checks
- Automations
- 24/7 server
- **Worktrees where Claude Code puts them** (done 2026-12-24, ADR 0204). To decide: a picker in the Files
  panel to look at another worktree of the repo.
- Multi-agent dispatch: nested Sessions, first version done (ADR 0205, 2026-12-24). A child's
  questions and approvals in the parent, and messaging children: done (ADR 0206, 2026-12-24). Hand-off and starting one as a fork: done
  (ADR 0211, 2026-12-24). Later: plan steps, shared notes. "Don't ask again" on the offer: done (ADR 0210, 2026-12-24).
- **Codex** (ADR 0213): the second harness. The trial (2026-12-26) is done: a rollout file opens in the
  transcript, and a Session starts, streams, asks, stops and resumes. Facts: [codex-facts](../architecture/codex-facts.md). Next, in order:
  1. Done 2026-12-26: index and sidebar. Codex Sessions are listed, searched, filed and reopened like Claude Code's; the harness is
     chosen when a Session starts.
  2. Done 2026-12-26: the real composer (ADR 0214): model, effort, images, modes, the card for MCP tool calls, the harness's name in UI
     texts.
  3. App tools through `dynamicTools` (no MCP server). Done 2026-12-26: the Next step card (ADR 0215), nested Sessions
     (ADR 0216) and `get_status` (ADR 0217). A thread keeps the tools it started with, so each reaches only new Codex Sessions.
  4. Forks (ADR 0218). Hand-off and `context: "fork"` (ADR 0219). Side chats (ADR 0220). Rewind and Edit (ADR 0221).
  5. Done 2026-12-26: one driver per harness in place of the checks in AppUI (ADRs 0222, 0223). Done 2026-12-27: what a harness may have (plan mode, restoring files, the terminal, …) as
     optional parts of its driver, and `AppModel` split into stores and coordinators (ADR 0232; [adding a harness](../architecture/adding-a-harness.md)).
     Also 2026-12-27: the index takes a list of transcript sources, and knows a conversation by its harness and ID (ADR 0235). Open: a rewind whose files
     can't be restored leaves Remote Control off until the next message, and quitting doesn't stop a restore that runs (30 s at most; the reaper finds it).
  6. Done 2026-12-26: Codex's questions, MCP forms and links, more access, "Always Allow" for an MCP tool (ADR 0224); its skills, `/compact` and `/review`, also against a branch or of a commit; the context bar. Commands that outlive their turn (ADR 0225). `/goal`, for Claude Code too (ADR 0226, 2026-12-27); later for goals: in nested Sessions, keeping the Mac awake, pausing one when all slots are taken. Connectors (ADR 0229); later for them: ChatGPT's apps, editing an entry, taking back "Always Allow". Plan usage by the selected Session (ADR 0227) and an Account per harness (ADR 0228), 2026-12-27; later for Accounts: device code, typing in an API key, logging out, moving Sessions between them. Later: `.jsonl.zst` files (off in Codex 0.180.0).
- **ACP agents** (idea, 2026-12-26, after Codex): one adapter for agents that speak the
  [Agent Client Protocol](https://agentclientprotocol.com) (Gemini CLI, Copilot CLI, Cursor, OpenCode and others). Not for
  Claude Code or Codex: their ACP servers are extra programs around the CLIs the app drives directly.
  - Prepared already: `ToolKind` has ACP's values.
  - To decide first: history. ACP doesn't say where an agent keeps its sessions; `session/load` (optional) replays one through a
    running agent, which breaks "viewing spawns zero processes". The way out is that the app records the updates it receives in
    its own file and reads that. It would then own that history, which needs an ADR.
  - Wait for v2: it has breaking changes and is a preview, and fork and rewind are still being designed.
- The mod runtime (JavaScriptCore, capability manifest), the shared WKWebView panel, the agent contract
- Native config editors: `/mcp`, `/hooks`, `/agents`, `/permissions`, `/memory` (`/mcp` done 2026-12-08 with MCP
  status, sign-in and plugin / claude.ai servers, ADRs 0129, 0130)
- CLI shortcut mirroring (Shift+Tab, ↑ recall) as remappable bindings
- **Repo dashboard** (idea, 2026-12-24): a page opened by clicking a repo's Section in the sidebar, one place to see
  and manage what belongs to that folder. No reminders or badges for it. First contents:
  - *Worktrees*: today's list (ADR 0061) for one repo, with size, last use, and which are safe to remove (no
    uncommitted changes, work merged). The ones other Claude
    apps made in `.claude/worktrees/` are listed too, marked as such.
  - *Instructions*, like the desktop app's: "Everyone on this project" (`CLAUDE.md`) and "Only me"
    (`.claude/rules/personal/instructions.md`), plus the personal ones for every repo.
  - *Memory*, like the desktop app's: the notes Claude saved for the folder, to read, edit and delete.
  - To decide first: memory and the personal instructions live in the Account's config folder, which the app never
    writes to (principle 2, ADR 0109). Showing them is fine; editing them needs a new decision.

## Worth investigating (2026-12-15)

Found while measuring the live-resize work (ADRs 0159–0162) with `scripts/dev/perf` (Release builds). Profile first,
then fix by doing less work, not by adding a second engine for a millisecond (ADR 0162).

**Performance**, most useful first:

1. ✅ **CPU while a reply streams** (done 2026-12-15). Every text delta (~28 a second) ran the whole update chain, and
   part of each update grew with the reply's length. Now: the streaming cell is updated in place, link attributes are
   set once and `canRewind` skips its database read during a turn; text reaches the transcript at most every 100 ms
   (ADR 0163); a streaming reply is parsed, built and compared only from where it changed. Whole turn (`perf stream`,
   now measured in instructions and energy; CPU time hides savings once work moves to efficiency cores): 2,400
   characters 9.4 → 4.6 G instructions, 2.43 → 1.05 J; 9,600 characters (`perf stream wt long`) 52.1 → 12.7 G,
   13.1 → 2.7 J. Launch, idle, scrolling, live resize and drift unchanged. Left: the turn's start (~0.3 s of CPU once
   a turn: AppKit animations and layout), and the sizer still measuring the streaming row (est. 5–10 %).
2. **Scrolling into rows for the first time** (profiled 2026-12-16, nothing changed). On a 120 Hz display `perf smooth`
   misses 18.2 % of frames on new rows and 17.0 % on rows already measured (worst 49 vs 42 ms; CPU 11.3 vs 10.4 s per
   ~31 s pass): rows seen for the first time add ~1 point, the rest is scrolling itself. In the new-rows pass
   (`PROFILE=1 perf smooth`, main thread ~8.1 s) measuring rows (`rowHeight`, mostly `ReplyTextCache.height`) is
   ~0.45 s and building the row views (`viewFor`, measuring included) ~0.6 s; the rest is framework: Core Animation
   commit ~4.4 s (drawing ~1.5 s, glyphs and reply backgrounds), SwiftUI hosting-view layout ~1.8 s (rows and the
   window's root view, half of it `updatePreferences`), the table placing row views ~0.75 s, and the bench's own
   accessibility scrolling path ~1.6 s (it sets the scroller's value, not a trackpad scroll, which may also bypass
   responsive scrolling). Measuring rows ahead in `staleQueue` could save at most ~0.45 s per pass and ~1 point of
   missed frames: not done. Tried and dropped: `safeAreaRegions = []` on the row hosts (no change).
3. ✅ **Idle CPU** (done 2026-12-16). Was 95 ms per 20 s (`perf bench`). A 60 s Time Profiler attach showed the
   Activity monitor's 3 s timer doing it all: re-reading every live-session file (a new `DateFormatter` per file was
   half of that) and bumping `tick`, which re-rendered every view showing an Attention state (the transcript's
   `canRewind` database read with it). Now the files are read only when their folder changes, the timer checks the
   known pids, and `tick` moves only while a write is decaying. 60 s idle: 160 → 52 samples (~17 ms per 20 s), with
   no file reads or view updates left. Discovery of commands re-ran once in one window (a real change under
   `~/.claude`), not on a timer.
   Then (2026-12-17, ADR 0173) no timers at all while nothing changes: the attention signals' 1 s timer and the
   Activity monitor's 3 s one are gone (Observation, process exit sources, a one-shot timer per write's end).
   A Session writing elsewhere had cost ~14 M instructions per append (the index rewrote its row, which re-ran every
   index observation; every view showing an Attention state re-rendered, the menu bar with a database read): now a
   `stat`. Release, 60 s, synthetic Sessions: idle 1.05 → 0.38 wakeups a second, 37 → 28 M instructions; a transcript
   growing every 0.5 s 2.41 → 0.30 % CPU, 1.7 G → 0.11 G instructions, 258 → 8 mJ. Real data, idle: 61 → 1 wakeups
   a minute. A build in a Workspace repo without `.claude` reached command discovery file by file (it watched the
   repo): 0.68 → 0.11 % CPU while ~200 files a second change, the same as idle. The open Session growing in another
   process (ADR 0174: one write per change, column by column; the selected record published only when what shows
   changes, its last activity read to the minute): 5.30 → 1.26 % CPU, 4,526 → 642 M instructions a minute. What's left at idle is other apps asking for
   accessibility attributes, and the plan usage card's minute.
4. ✅ **Launch** (done 2026-12-16). `perf bench`'s ~750 ms is mostly the bench's own overhead (Python timestamps,
   polling, `open`). Measured from the process's start to the window on screen (polled every 1 ms), the app took 455 ms,
   against ~255 ms for an empty SwiftUI app with the same window. The bundled fonts now warm up off the main thread
   (ADR 0166): a font's first draw made Core Text work out its languages inside the window's first frame; 455 → 410 ms.
   The sidebar's first snapshot is read at once (ADR 0167): with a Workspace, the first frame showed the no-Workspace
   hint, then the Workspace card jumped in and the list was built again ~100 ms later; now the first frame is complete
   (17 Sessions: 404 ms with the wrong sidebar → 486 ms with the right one). The bench's fixtures have no Workspace, so it
   never showed this. With the bench Session open at launch, 499 → 460 ms. `perf compare 4a74f04 .` saw no change in its
   `launch_window_ms` (634 → 638): its polling (Python timestamps, `pgrep` and a window list per step) adds ~200 ms and
   ±30 ms, too coarse for 40 ms. Launch CPU +30 ms (the warm-ups, on a background core); idle, scrolling, memory and
   resize unchanged.
   Left, ~150 ms above the empty app, all framework: `NavigationSplitView` ~55 ms (each column is its own hosting view,
   built inside the split view controller's constraint pass), the sidebar's `List` ~36 ms even when empty plus ~5 ms per
   visible row (its per-row hosting; no single row modifier stands out), the top bar ~12 ms, dyld ~25 ms (binding the
   39 MB binary's symbols). Going lower means replacing native parts; not worth it.
5. **Switching Sessions.** About 80 ms from the click to the new rows, the longest frame 40–50 ms, ~140 ms of CPU
   (`perf switch`), the same for a 46-line and a 1.2 MB Session. A quick profile found no single culprit: per switch,
   ~60 ms of SwiftUI update and Core Animation drawing of the new table, ~15 ms reloading it (`scrollToEnd`
   measuring rows), ~7 ms reading the Session's record on the main thread, ~6 ms removing the old table; the
   outline and the changed files are read in the background. The table is rebuilt for each Session on purpose
   (`.id(ObjectIdentifier(transcript))`, from `4a6f367`: the coordinator holds its model). The one big lever is keeping
   one table and its cells across Sessions, a larger change; only if switching starts to feel slow.

Not worth chasing: the last ~1.4 ms of a narrow live resize (the split view ~2 ms, the sidebar list ~0.8 ms, hover
~0.5 ms and TextKit: it would take replacing native parts or a second text engine), preparing a long Session's resize
start while idle (13 ms, once per drag), memory (76 MB at launch, 110 MB after scrolling).

**Not about speed, but worth fixing:**

- ✅ **`PlanModeTests` fail on a machine that ran the tests before** (done 2026-12-16): they read `UserDefaults.standard`,
  so the last picks earlier runs saved (`newSessionEffort`, `newSessionMode`, ADR 0156) leaked in. `AppModel` now takes
  its `defaults` (`.standard` in the app), and the AppUI tests give each model a `MemoryDefaults` (TestFixtures), never
  written to disk.
- ✅ **A flaky AppUI test** (done 2026-12-16): `LineFoldsTests.theCodeViewFoldsAndUnfolds` (a folded line's top moved
  28 pt, about one full run in eight) and, found with it, `TranscriptTableTests`' panel test (a reply 711 pt wide
  instead of 728, most full runs). One cause: with a mouse attached, macOS switches a process from overlay to legacy
  scrollers about half a second after its first scroll view, so a full run's later tests got legacy scrollers, some
  mid-test. The code view, narrowed by the scroller, scrolled its selection back into view (NSTextView); the test now
  tiles before measuring and no longer waits after the unfold. The transcript's insets centered the column in the
  frame, not the clip view, so with legacy scrollers it was 17 pt narrower and off center in the app too: fixed, and
  the panel test runs with both styles. Ten full AppUI runs in a row passed.
- ✅ **The swap to the JSONL row jumps 36 pt in `thinking`** (done 2026-12-16): the document shrank and the last prompt
  moved down when the reply's row replaced the streaming one (`scroll-trace-check`, every run). Since 505a8b0
  (2026-12-09) thinking with no text, the CLI's default, gets no step in the transcript, but the streaming row still
  drew a "Thinking" run for it. `InFlightRowView.parts` now leaves it out too: 0 jumps in three `thinking` runs, and in
  `plain`, `short` and `tools`.
- ✅ **Opening a Session sometimes leaves the end 14–38 pt short** (done 2026-12-16): right after the rows load, the
  sidebar's late rebuild changed the transcript's column and the end was restored, then lost again (4a74f04: 8 opens
  in 9). Since 68f3327 the sidebar is complete in the first frame and opening no longer changes the column (0 in 22
  opens, Debug and Release). The loss itself remained on any column change at the end: hiding or showing the sidebar
  or the environment card left the end 20–38 pt short most times. The reply text views it resized scrolled their
  insertion point into view (NSTextView); they no longer scroll while resized. 0 in 12 toggles, no drift (`perf
  drift`). The code view does the same (`CodeNSTextView`: a Files panel resize can scroll it to its selection),
  not changed.
- ✅ **Table row lines (ADR 0087) are never drawn** (done 2026-12-16): TextKit 1 fills a text block's borders through
  the layout manager's `fillBackgroundRectArray`, which `ReplyLayoutManager` leaves empty (it draws the selection
  itself). Fills in the hairline's colour now go through, snapped to whole points: collapsed borders straddle the
  cell's edge, and the translucent line drew a brighter dot where two cells met.
- ✅ **A reply that starts with a code block had its card's top edge cut off** (verified and fixed 2026-12-16): the
  card's padding and language label are its first line's spacing before it, and TextKit gives the text's first
  paragraph none, so the card started 33 pt (12 without a label) above the reply. `ReplyTypesetter` keeps that
  spacing for a leading code block only (a heading's stays off at the top), and heights are measured to the used
  rect's bottom.
