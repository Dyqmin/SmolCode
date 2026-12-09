---
number: 0142
title: The app serves its own tools to headless Sessions as SDK MCP servers; first tool wrap_up, the Next step card
status: proposed
date: 2026-12-09
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/cli-facts.md]
---
## Decision

**SmolCode serves its own tools (App tools) to the Sessions it runs headless**, as the official desktop app does
with its `ccd_*` servers (cli-facts, "Desktop app tool surface"). They are MCP servers hosted inside the app and
carried over the stream-json control channel the headless Runner already owns (cli-facts, "MCP servers hosted by
the app"). The first App tool is `wrap_up`, drawn as a **Next step** card. PR tools, Session tools and app
controls come later, each with its own ADR, on this base.

### The base

- **Transport: SDK MCP servers.** Every headless spawn declares the enabled App tool servers in its
  `--mcp-config` as `{"type":"sdk","name":…}`. The CLI's `mcp_message` control requests are answered by the
  Runner's `AppToolHost` (JSON-RPC `initialize`, `tools/list`, `tools/call`). No extra process, no port, and the
  server lives exactly as long as the `claude` process (principle 1 holds).
- **A registry from day one** (principle 6). `AppToolRegistry` holds `AppToolServer`s (a name, its tools, an
  MCP `instructions` text); an `AppTool` has a name, our own description and input schema, `alwaysLoad`, an
  approval policy and a handler. Adding a tool is adding an entry. The registry is data the Runner reads, not a
  switch in the Runner.
- **Names.** One server per group, so a group can be denied as a whole: `<app>_turn`, later `<app>_pr`,
  `<app>_session`, … with `<app>` from `AppIdentity` (lowercased), never hard-coded. Tools in JSONL read
  `mcp__smolcode_turn__wrap_up`. We don't reuse the desktop app's `ccd_*` names.
- **Approval.** The CLI asks `can_use_tool` for App tools like any MCP tool (probed). The Runner answers it
  itself from the tool's policy: `automatic` (UI-only tools like `wrap_up`) is allowed without a card; `ask`
  (anything that acts, e.g. a later `set_auto_merge`) goes through the normal approval card.
- **State flows from the JSONL** (principle 3). A UI tool's handler does nothing but return a short text
  ("Shown to the user."). The card is drawn from the persisted `tool_use` input, so it survives restarts,
  works in viewing (zero processes), and the same row also draws the desktop app's own
  `mcp__ccd_turn__wrap_up` from desktop-run Sessions. The read side keeps a tool-name registry with aliases
  (ours and `ccd_*`) instead of today's `mcp__ccd_` prefix check (`ToolRunSummary.isHidden`).
- **Capability.** `StrategyCapabilities.appTools`. Headless: yes. Terminal: no (the TUI has no control
  channel); the UI shows no Next step card for Sessions run there, except from what the JSONL already holds.
- **Not Connectors.** App tool servers don't appear in the Connectors chip or the MCP Servers sheet;
  `mcp_status` rows with `source: "sdk"` are filtered out there. With the folder's `MCPSelection` = `none`, our
  servers are still in the inline config (they survive `--strict-mcp-config`, probed). A setting per group
  switches it off (then it isn't declared at all).
- `MCPHelperProcess` (status and sign-in only) declares no App tools.

### The first tool: `wrap_up` → the Next step card

- **Input** (our schema; shaped like the desktop app's, which we read from its transcripts): `recap` (2–3
  sentences: what changed, what was checked, what wasn't), optional `ask` (one question, ≤ 100 characters,
  only when the next move is the user's), optional `answers` (1–2 button labels, 1–3 words, recommendation
  first), optional `blocked` (the work stops until the user answers).
- **Drawn** as a quiet card at the end of the turn in the transcript: the recap as body text, the question in
  primary weight, the answers as buttons in our button family. It's not an approval card: nothing waits on it
  unless `blocked`.
- **A button sends its label as the next prompt** (an explicit click on a visible label, unlike a Visual's
  `sendPrompt`, which only fills the composer). Once the user sends anything, the buttons go inert.
- **`blocked: true` makes the Session "needs you"** (Attention), like the desktop app ("the app marks the
  session as waiting on them"). Without it the Session ends as "done but not reviewed" as usual.
- **App actions** (the desktop app's `commit`, `create_pr`, `fix_ci`, …) are not in our schema until those
  features exist. We don't offer `update_plan`: the CLI's own `TodoWrite` / `TaskCreate` already give Task lists.

### When built

Update `runners.md` (App tool host, approval answering, spawn flags), `read-model.md` (tool-name registry,
Next step row), `overview.md` (new types in `Runners` and `ReadModel`), `glossary.md` (**App tool**, **Next
step**), `visual-design.md` (the card), and change this ADR's status to accepted.

## Why

@Dyqmin, after we found ~95 hidden tools in the desktop app: `update_plan` and `wrap_up` are called on nearly
every desktop turn, and PR syncing and Session management look worth having. The Next step card fits
principle 4 directly: one place to see what happened and what is yours to decide, which is what resuming a
Session needs. The base had to come first, because every later App tool needs the same host, names and
approval rule.

SDK servers are the Agent SDK's public mechanism (typed in `sdk.d.ts`), not a hidden flag, and the desktop app
depends on them, so the risk of them disappearing is lower than for `--permission-prompt-tool`.

## Limits

- **Cost per turn.** An `alwaysLoad` tool's definition is in every request (about 1 KB for `wrap_up`), and a
  `wrap_up` at the end of a turn adds one model round trip (the turn ends after its result). To measure on real
  turns before accepting; it may be the reason to make `wrap_up` a setting.
- **Only headless Sessions get App tools.** Terminal Sessions would need a stdio bridge (below).
- The model calls `wrap_up` only if told to: the tool description and the server's `instructions` carry that,
  in our own words. Whether `instructions` reaches the system prompt is not yet probed (cli-facts ❔).
- If the app ever fails to answer an `mcp_message`, the CLI's behavior is unprobed; the host must always
  answer, with a JSON-RPC error when it has to.
- The CLI simulator (`scripts/fake-claude`, recorder, schema) must learn to replay and record `mcp_message`
  exchanges before the live transcript tests can cover App tools.

## Replaces / alternatives considered

- **A stdio MCP helper** (a small binary in the bundle, started by `claude` from `--mcp-config`, talking back to
  the app over XPC or a socket): works for terminal Sessions too, but adds a process per Session and an IPC
  channel. Rejected for now; the way to bring App tools to terminal Sessions later.
- **An HTTP MCP server inside the app** (localhost port, per-Session token): no extra process, but a listening
  port any local process can reach, and a lifetime that isn't the Session's. Rejected.
- **Reusing the desktop app's `ccd_*` names**, so our calls read as the desktop app's: rejected. It would
  pretend to be another app's server, and the desktop app might act on them. The read side aliases instead.
- **Offering `update_plan`**: rejected, it duplicates the CLI's task tools that we already draw.
