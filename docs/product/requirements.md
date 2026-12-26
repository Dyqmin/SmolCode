# Requirements

Features by area. **M1** = Milestone 1, **M2** = Milestone 2, **later** = deferred (see the
[roadmap](roadmap.md)). Architecture for each area is linked.

## Read model and index ([read-model](../architecture/read-model.md))

- M1: Index every Session under `~/.claude/projects` lazily: metadata (cwd, first prompt, titles,
  timestamps, git branch), file mtime, size and inode. Re-read only files that changed.
- M1: Offset-based incremental reading (`readOffset`, `lastSeenOffset`). Rewrite detection (size below
  offset, or inode changed).
- M1: Lenient decoding. Unknown entries become an "unsupported" row and are visible in a debug view with
  their raw JSON.
- M1: Live-tail Sessions started in a plain terminal via FSEvents.
- M1: FTS5 index over user prompts across all Sessions.
- M1: Memory grows with what's visible, not with transcript length.

## Sessions and transcript

- M1: Grouped transcript: consecutive tool calls collapse into one step. Errors never collapse. Tool results
  are collapsed by default and laid out only when expanded.
- M1: Markdown rendering (`swift-markdown` → `AttributedString`).
- M1: Compaction points marked in the transcript.
- M1: Catch-up card from `lastSeenOffset`.
- M1: Session names from `custom-title` / `ai-title` / `agent-name` (the latest wins); fallback is the first
  prompt. Rename Session… gives one a name in the app only (ADR 0187).
- M2: Syntax highlighting, native and in-process (no web views, no JavaScriptCore highlighters), with grammars
  current enough for today's frameworks: giallo with VS Code's TextMate grammars (ADR 0111, replacing
  tree-sitter, ADR 0034).
- M2: Diff view as a primary output, from `file-history-*` entries and tool inputs.
- M2: Context meter per Session. Cache ring with hit ratio (cache-read tokens / input tokens).
- M2: The Session bar's prompt cache timer with Usage (context with a breakdown, cache time left, Remote Control),
  the environment card (environment, branch, changes), mode, model, effort and context under the field, plan
  usage in the sidebar (ADR 0103).
- M1: Streaming text with an anchored scroll that appends without reflowing existing content
  (headless Strategy).

## Running ([runners](../architecture/runners.md), [process-lifecycle](../architecture/process-lifecycle.md))

- M1: **Headless Strategy, the default** (stream-json) behind the native composer: streaming deltas,
  native approvals (inline cards with once / this session / always), ephemeral in-flight rows matched by
  `uuid` (ADR 0027).
- M1: Embedded terminal Strategy as the second option (SwiftTerm, Runner-owned view, capped scrollback),
  for TUI-only built-ins and as an escape hatch.
- M1: Strategy switching between turns. "Open in terminal" switches Strategy, with a launching state.
- M1: A setting that makes the terminal the default for all Sessions (billing safeguard).
- M1: Opening the terminal on a view-only Session spawns the process on demand, with a visible launching
  state.
- M1: Session lock (lockfile plus a live-process check).
- M1: Process groups, Marker, Ledger, audit, reaper on launch, idle timeout, concurrency limit (default
  4, configurable; at the limit, stop the least recently used idle Session).
- M1: "Needs you" detection for terminal Sessions (ADR 0164: the TUI's OSC 7501 program status, CLI 2.1.326 or
  later; it replaced the injected hooks of ADR 0029).
- M2: Per-session MCP (`--mcp-config` + `--strict-mcp-config`).
- Later (done 2026-12-08): MCP status, sign-in, plugin servers and claude.ai connectors switchable per Session
  by deny rules (ADR 0129); the native `/mcp` editor through `claude mcp` (ADR 0130).

## Attention

- M1: Each Session shows which billing path its turns ran on (`entrypoint`: `sdk-cli` vs `cli`), ADR 0027.
- M1: Four Attention states as dots (pulsing while waiting, ADR 0067), tooltip, header text, accessibility label.
- M1: A shortcut to jump to the next Session that needs you.
- M1: Stable ordering.
- M1: A Dock badge and a notification for "needs you" only.
- A sound when a Session the app runs needs you or finishes: None (the default), a macOS sound or the user's own file, chosen in Settings (ADR 0067, 0069).

## Workspaces ([workspaces](../architecture/workspaces.md))

- M1: Workspace › Section › Session in the sidebar. Default Sections, one per repo.
- M1: A Workspace holds only Sessions started in the app or imported; the rest are "Unsorted" (ADR 0049,
  replacing auto-assignment by cwd). Any Section can be deleted.
- A Workspace can opt in to "Show Sessions from other apps": the Sessions in its folders show up, computed when
  read (ADR 0128).
- M1: New Sessions pick their repo from the Workspace's repos.
- M1: Workspace switcher (the Workspace menu from the sidebar's Workspace card, ⌃1…⌃9; ADR 0090).
- M2: Custom Sections and drag-and-drop between them.
- M2: A sign of Sessions needing attention in other Workspaces (a dot on the Workspace card and in the
  Workspace menu; the jump bar was removed in ADR 0090).
- M2: Offer to stop idle processes in the Workspace being left.

## Commands, composer, Picker ([commands](../architecture/commands.md))

- M1: Command registry. Discovery of custom commands, skills and plugin commands (user and project scope)
  from files only.
- M1: Built-in CLI commands registered as `terminalFallback`. They run only while the Session is idle.
- M1: The Picker, opened by `/` at the start of a message, with inline filtering, ranking (recently used,
  then fuzzy), source and scope labels, and the literal-text escape rules.
- M1: The native composer is the main input (a real Mac text field: spell check, dictation, Writing Tools).
- M1: The Chip, with an argument-hint placeholder, backspace back to text, and serialization on send. The
  headless Strategy sends `/name args` as the message; the CLI expands custom commands and skills itself.
- M2: Prompt history (Ctrl+R): FTS5 search filterable by project. Return inserts, ⇥ switches scope (ADRs 0093, 0101). Restoring a
  prompt re-creates its Chip.
- Later: CLI shortcut mirroring (Shift+Tab permission modes, ↑ recall) as remappable registry bindings.

### Built-in command porting list

Every built-in starts as **fallback** (runs in the terminal). Port one at a time by changing its handler.
In headless mode, any unknown `/x` goes to the fallback. The authoritative list of what works headless comes
from the stream-json init event (`slash_commands`, `terminal_slash_commands`); see
[cli-facts](../architecture/cli-facts.md).

| Group | Commands | Handler today | Target |
|---|---|---|---|
| Session controls | `/clear`, `/compact`, `/model`, `/effort`, `/fast`, `/rename`, `/resume`, `/goal` | `/model` and `/goal` intents (ADR 0226), `/compact` headless prompt (M2); the rest fallback | intent |
| Info views | `/context`, `/usage`, `/cost`, `/status`, `/insights`, `/recap` | `/context`, `/usage` nativeView (M2); the rest fallback | nativeView |
| Config editors | `/mcp`, `/hooks`, `/agents`, `/permissions`, `/memory`, `/config`, `/output-style` | `/mcp` nativeView (ADR 0130); the rest fallback | nativeView (later) |
| Terminal-only | `/doctor`, `/color`, `/focus`, `/reload-plugins`, `/login`, `/logout`, `/ide`, `/terminal-setup` | fallback | fallback (stays) |
| Other built-ins | `/init`, `/review`, `/security-review`, `/ultrareview`, `/import`, `/autocompact`, … | fallback | prompt or fallback, case by case |

## Layouts and theme ([layouts](../architecture/layouts.md))

- M1: Component registry and the default UI as a Layout file (JSON), bundled and overridable from the
  config folder, with hot reload via FSEvents.
- M1: Theme tokens (colors, spacing, the spring). Reduce Motion support.
- Later: JavaScriptCore behavior mods, a shared WKWebView panel, the agent contract (AGENTS.md, JSON Schema,
  `.d.ts`, `check` command, control socket).

## Diagnostics

- M1: Debug view: app footprint, each Session's process group (age, footprint), Ledger contents, the last
  audit result, unsupported JSONL rows.
- M1: Memory tests (`XCTMemoryMetric`) for launch, a huge transcript, Workspace switching and spawn/kill
  cycles.
