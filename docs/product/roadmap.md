# Roadmap

Status: **Milestone 1 built, pending review** (2026-11-27): all 22 steps done; open decisions are in the review notes. Requirements per area are in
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
    overage. Remaining: the account owner checks the usage page for any extra-usage charge.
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

## Later (deferred, ADR 0021)

- Task queue
- One-click worktrees
- Per-repo done-checks
- Automations
- 24/7 server
- Multi-agent dispatch
- The mod runtime (JavaScriptCore, capability manifest), the shared WKWebView panel, the agent contract
- Native config editors: `/mcp`, `/hooks`, `/agents`, `/permissions`, `/memory`
- CLI shortcut mirroring (Shift+Tab, ↑ recall) as remappable bindings
