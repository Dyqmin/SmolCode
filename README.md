# SmolCode

A native macOS app for working with Claude Code sessions. It wraps the real `claude` CLI and uses far less
memory than the official desktop app.

This page explains **how the app works**: what it reads, how it runs `claude`, and which CLI features it
depends on. Details and evidence live in [`docs/`](docs/); every CLI fact is in
[`docs/architecture/cli-facts.md`](docs/architecture/cli-facts.md), checked against `claude` 2.1.332.

---

## The idea in one picture

```
   you browse  ──►  app reads ~/.claude/projects/*.jsonl      (no claude process needed)
   you type    ──►  app runs `claude -p` for that session     (process only while working)
                         │
                         └─► claude writes the .jsonl ──► app shows it
```

- **Reading never starts a process.** Every session Claude Code ever ran is already saved as a `.jsonl`
  file. The app reads those files directly.
- **A `claude` process runs only while a session is being worked on**, and the app stops it after 5 idle
  minutes. The desktop app keeps one alive per session (100–250 MB each).

---

## Part 1: Reading sessions (no process)

Claude Code saves every session to:

```
~/.claude/projects/<folder>/<session-id>.jsonl
```

- `<folder>` is the session's working directory with every non-letter/digit replaced by `-`
  (`/Users/me/repo` → `-Users-me-repo`). The conversion is lossy, so the app reads the real directory from
  inside the file.
- Each line is one JSON event: your prompt, a reply block, a tool call, a tool result, a title, and so on.
- The app **only reads** these files. It never writes anything under `~/.claude`.

How the app keeps this fast:

| Technique | Why |
|---|---|
| A SQLite index (GRDB) of all sessions | The sidebar shows titles, dates and repos without opening files |
| Remember how far each file was read (`readOffset`) | Only new lines are read when a file grows |
| Skip `api-request*` lines without parsing them | They make up ~30 % of the data and can be 2 MB per line |
| Unknown line types become "unsupported" rows | The format changes between CLI versions; nothing crashes |
| Remember where you last looked (`lastSeenOffset`) | The "since you last looked" card shows what changed |

---

## Part 2: Running a session

There are two ways the app can run `claude` for a session (called **Strategies**):

| | **Headless** (main) | **Terminal** (backup) |
|---|---|---|
| What runs | `claude -p` with no screen, talking JSON to the app | The normal `claude` terminal UI, shown inside the app |
| You type in | The app's native text box | The terminal |
| Approvals | Native cards in the app | The terminal's own prompt |
| Used for | Everyday work | Terminal-only commands (`/doctor`, …), or when something misbehaves |

Both work on the **same session**. You can switch between turns, and each side sees the full history.

### What `claude -p` is

`claude -p` ("print mode") is Claude Code without its terminal UI. The same Claude and the same sessions,
but instead of drawing a screen it exchanges JSON lines with whoever started it. The official Agent SDK uses
the same mode.

### The exact headless command

```sh
claude -p --input-format stream-json --output-format stream-json --verbose \
  --include-partial-messages --permission-prompt-tool stdio --session-id <new-uuid>
```

| Flag | Why |
|---|---|
| `--input-format stream-json` | The app sends messages as JSON lines on stdin |
| `--output-format stream-json` | `claude` answers with JSON lines on stdout |
| `--verbose` | Required with stream-json output |
| `--include-partial-messages` | Live text as it's generated |
| `--permission-prompt-tool stdio` | Approval requests go to the app (see below) |
| `--session-id <new-uuid>` | A new session with an ID the app chose; `--resume <id>` continues an existing one |

Required rules, each learned by testing:

- **Keep stdin open.** One process serves many turns while stdin stays open, and it exits when stdin closes.
- **`--permission-prompt-tool stdio` is required.** Without it, `claude -p` silently denies every tool
  that needs permission. The flag is hidden from `claude --help`, but the official SDK depends on it.
- **Never send Ctrl+C (SIGINT) to a headless process.** It kills the whole process. To stop a turn, send
  the interrupt message instead (below).
- **Strip inherited Claude Code variables** (`CLAUDECODE`, `CLAUDE_CODE_*`, `CLAUDE_PID`, `CLAUDE_EFFORT`,
  `AI_AGENT`) before starting `claude`. If the app was launched from inside a Claude Code session, they turn
  off transcript saving in the child.

### Messages the app sends (stdin)

```jsonc
// a prompt
{"type":"user","message":{"role":"user","content":"Fix the failing test"}}

// stop the current turn (the process stays alive)
{"type":"control_request","request_id":"r1","request":{"subtype":"interrupt"}}
```

### Messages the app receives (stdout)

| Line `type` | Meaning | App does |
|---|---|---|
| `system` / `init` | Turn started; lists available commands, model, cwd | Learn which `/commands` work headless |
| `stream_event` | Live pieces of text as they're generated | Show text appearing live |
| `assistant` | One finished reply block (text, thinking, or tool call) | Show it as a temporary row |
| `user` | A tool result | Show it |
| `control_request` | **Claude needs you**: approval, question, or plan | Show an inline card, send the answer back |
| `rate_limit_event` | Plan usage (5-hour / 7-day) | Optional usage display |
| `result` | Turn finished (cost, tokens) | Mark the session "done, not reviewed" |

### Approvals, questions and plans: one channel

When Claude wants to use a tool that needs permission, `claude -p` sends:

```jsonc
{"type":"control_request","request_id":"abc","request":{
  "subtype":"can_use_tool","tool_name":"Write",
  "input":{"file_path":"/repo/hello.txt","content":"hi"},
  "description":"hello.txt",
  "permission_suggestions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}]}}
```

and waits. The app answers:

```jsonc
// allow
{"type":"control_response","response":{"subtype":"success","request_id":"abc",
  "response":{"behavior":"allow","updatedInput":{ /* the input, unchanged */ }}}}

// deny
{"type":"control_response","response":{"subtype":"success","request_id":"abc",
  "response":{"behavior":"deny","message":"Denied by user"}}}
```

The same channel covers two more cases (both carry `requires_user_interaction: true`):

- **Claude asks you a question** (`tool_name: "AskUserQuestion"`): allow it, with your answers in
  `updatedInput.answers` (`{"<question>": "<answer>"}`). Without answers, Claude is told you didn't answer.
- **Plan mode** (`tool_name: "ExitPlanMode"`): allowing it approves the plan and leaves plan mode.

### Why replies show up twice (and how the app avoids it)

- The stream sends each reply block as soon as it's done.
- The `.jsonl` file gets the reply only when the **whole** reply is finished (about 0.1 s after).
- Both carry the same `uuid`. The app shows the stream version as a temporary row, then swaps in the file
  version with the same `uuid`. Nothing is rendered twice.

---

## Part 3: Terminal sessions and hooks

In the terminal Strategy the app shows the real `claude` UI and **never reads the screen**. So how does it
know a terminal session needs you? **Hooks.**

When the app starts `claude` in the terminal, it adds hooks for that one process only:

```sh
claude --resume <id> --settings '{"hooks": { ... }}'
```

`--settings` adds to your own settings; nothing is written to your config files. Each hook runs a tiny
command that forwards the hook's JSON to the app over a local socket.

| Hook | Fires when | App shows |
|---|---|---|
| `UserPromptSubmit` | You sent a prompt | **working**; clears "needs you" (a denial fires nothing else) |
| `PermissionRequest` | A permission prompt appears, **immediately** | **needs you** |
| `PostToolUse` | The tool ran (you answered) | clears "needs you" |
| `Stop` | The turn ended | done, not reviewed |
| `Notification` | 5–10 s after a prompt (`permission_prompt`) | backup for "needs you" |

Each hook also sees the app's **marker** variable (`SMOLCODE_SESSION=<id>`), so the app knows which session
it belongs to.

One more thing about the terminal: a folder that has only been used headless can show Claude Code's
**"Do you trust this folder?"** dialog the first time it opens in the terminal. You answer it there; the app
never answers it for you.

---

## Part 4: Keeping processes under control

| Rule | How |
|---|---|
| Each session is its own process group | Stopping a session stops everything it started |
| Every process carries a marker | `SMOLCODE_SESSION=<id>`, inherited by child processes |
| A ledger records every start | Session, process group, pid, start time |
| Regular audit | Any marked process not in the ledger is a leak: kill it and log it |
| Cleanup on launch | Leftovers from a crash are killed (start time checked, so a reused pid is never hit) |
| Idle timeout | 5 minutes without activity → stopped (resuming is cheap) |
| At most 4 running sessions | Starting a 5th stops the least recently used idle one |
| One process per session | A lock file, plus `~/.claude/sessions/<pid>.json` (Claude Code's list of running sessions) |

Stopping a process: `SIGTERM` to the group → wait ~2 s → `SIGKILL` if anything is left. (In headless mode
"stop the turn" is the interrupt message; stopping the process is this sequence.)

---

## Part 5: Billing

- You need a Claude **subscription**. API-key setups aren't supported.
- Anthropic's support article says `claude -p` currently draws from your **subscription limits**. A planned
  separate credit pool was paused.
- Each session shows which path every turn used (`sdk-cli` = headless, `cli` = terminal), read from the
  `.jsonl`.
- If billing for `claude -p` changes, one setting makes the terminal the default for all sessions.

---

## Code and docs map

| Where | What |
|---|---|
| `SmolCode/` | The Xcode app target; only hosts the UI module |
| `Packages/SmolCodeKit/` | All code, one module per area (`ReadModel`, `SessionIndex`, `Runners`, `Processes`, …) |
| [`docs/product/`](docs/product/) | What we build and why; [roadmap](docs/product/roadmap.md) |
| [`docs/architecture/`](docs/architecture/) | How each part works |
| [`docs/decisions/`](docs/decisions/INDEX.md) | One file per decision (ADR) |
| `scripts/check-docs` | Checks the docs are consistent |
| `scripts/make-fixtures` | Generates the fake test data |

Build and test:

```sh
cd Packages/SmolCodeKit && swift test
xcodebuild -project SmolCode.xcodeproj -scheme SmolCode -destination 'platform=macOS' build
```

## Sharing a build

`scripts/make-release` writes `dist/SmolCode-<version>.dmg`: a Release build for Apple silicon and Intel,
ad-hoc signed, with an Applications shortcut and `scripts/release/Read Me First.txt`.
It isn't notarized (no paid developer account, ADR 0081), so friends open it once with System Settings ›
Privacy & Security › **Open Anyway**. Bump `MARKETING_VERSION` in Xcode before sharing a new version.
