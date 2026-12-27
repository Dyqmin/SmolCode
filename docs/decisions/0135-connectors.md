---
number: 0135
title: Connectors are switched per folder from the environment card's chip, connected and given tool permissions in their sheet, and nothing is written to the CLI's config
status: accepted
date: 2026-12-09
decided-by: "@Dyqmin"
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/product/requirements.md, docs/product/roadmap.md, docs/product/review-notes.md, docs/architecture/runners.md, docs/architecture/cli-facts.md, docs/architecture/process-lifecycle.md]
---
## Decision

Everything about Connectors but two things: changing the config's servers is ADR 0130, and what differs per harness is ADR 0229. What is said of flags and
control requests here is Claude Code's. (Put together 2026-12-28 from this ADR, ADRs 0131, 0132, 0134 and 0136, and what still held of 0129 and 0133.)

**Name.** In the UI the MCP servers a Session can use are **Connectors**, like in the desktop app, whatever they are underneath: a config file's server, a
plugin's, a claude.ai connector. "Server" stays the kind shown under each one, and `MCP…` the name in code.

**Switches**

- **One switch state per folder and Account** (app defaults `mcpFolderSelections`, `MCPSelection`; absent = all on). Every Session in the folder runs with it,
  new ones included. Dominik: "keep the state across all Sessions in a folder the same".
- **Stored as what's off** (`excluding`), so a server added later is on.
- **Switching** stops the idle headless processes of the folder's Sessions, so their next turn starts with it. Busy ones and open terminals pick it up on
  their next start.
- **A switched-off server is denied, not unloaded:** one `--disallowedTools=mcp__<server>,…` argument (the `=` form, so it can't swallow a positional prompt).
  That works for plugin servers and claude.ai connectors, which `--mcp-config` can't carry, and writes nothing. All off is `none`:
  `--strict-mcp-config` without servers, so nothing loads.
- **`mcp_toggle` is never sent:** it persists to `~/.claude.json` (principle 2).

**One place to switch** (was ADRs 0134, 0136)

- **The Connectors chip** in the environment card, like the folder and branch chips: "6 connectors ⌄", "4 of 6 connectors" when some are off, "Connectors"
  before any status. Its popover has the switches, Refresh, Manage… (the sheet) and a footnote: the status's age, where switches apply, how many more
  need a sign-in or failed. No button beside the composer's + or in a bar. With the card hidden, `/mcp` opens the sheet.
- **One icon column:** every row and chip of the card puts its icon in a fixed-width slot (`CardIcon`) at the same inset, with the same gap to its text
  (`CardRowButtonStyle`).

**Only usable servers** (was ADR 0131)

- **The popover lists only what the agent can use.** A server that needs a sign-in or failed isn't listed, and has no Sign In there. Rows have the names
  people know ("Asana" with "Design plugin" under it), not `plugin:design:asana`.
- **Those servers are off in every Session:** their tools are denied at each spawn, on top of the folder's switches. Such a server offers only an
  `authenticate` stub, which a headless Session can't finish.

**Status**

- **From `mcp_status`,** asked of a Session's running process: when the popover opens, once the process has started and its servers have settled, and after a
  turn, at most once a minute. None of that spawns anything.
- **Refresh** without a running process starts a **helper**: a `claude -p` in stream-json in the folder, under its Account, with `--no-session-persistence`
  and no prompt, so no model call. It asks until no server is pending (at most 15 s), then stops. Only a click starts it, and it goes through the
  supervisor (ADR 0003).
- **Saved** (`mcp-status.json` in the app's support folder: names, states, addresses without queries, tool lists; never a config) and read at launch. Its age
  is shown.
- **The Account-wide part** (claude.ai connectors, plugin servers) is shared by every folder of the Account; the newer of the two wins.

**The Connectors sheet** (`/mcp`, Manage…; was ADRs 0131, 0132)

- **Active** and **Not active**, like the desktop app's page, with the kind and the host or command under each. A failed server shows its error.
- **Connect** sends the hidden `mcp_authenticate` (to the running process, else a helper) and opens the answer's page in the browser.
  - OAuth servers: the CLI takes the browser's callback itself. The app asks for the status every 2 s, for up to 5 minutes.
  - claude.ai connectors: the sign-in ends on claude.ai, so the row shows **Done**, which sends `mcp_reconnect` and reads the status again.
  - A server whose sign-in takes no new clients can't be connected; its row says why.
- **Disconnect:** a claude.ai connector opens claude.ai's connector settings, as the CLI can't do it (`mcp_clear_auth` refuses them). Others run
  `claude mcp logout`. First-party ones on `api.anthropic.com` have none.
- **⋯ menu:** Refresh Tools List (`mcp_reconnect`, then the status), Disconnect, Details, and Remove… for config servers.
- **A page per server:** its address, status, origin, the names (never values) of its variables or headers, and its tools in two groups, **Interactive** and
  **Read-only**.
- **Tool permissions,** per tool or group: **Needs approval** (default), **Always allow**, **Blocked**. They're the app's own data, per Account
  (`mcpToolPolicies`), passed at each spawn as `--allowedTools=` and in the one `--disallowedTools=` (deny wins). Needs approval adds nothing, so Claude
  Code's settings and the Session's mode decide. A change restarts the Session's idle process; others pick it up when they next start.

## Why

- **Per folder:** one rule people can predict without reading anything. In practice nobody switches a server off for one Session only.
- **One place:** a button beside the composer and a row in the card were two instances of the same thing in one view. Things picked in the card look and
  behave alike.
- **Only usable servers:** one that waits for a sign-in does nothing in a Session but tempt the model into a sign-in it can't do. The popover is a switchboard;
  connecting accounts is a settings task, done once.
- **Flags and the control channel:** they're the CLI's own way for a host's choices, and reach plugin and claude.ai servers without a second writer of its
  settings.

## Consequences

- Two Sessions in one folder can't run with different Connectors. Choices made per Session before (`session_mcp`) aren't read; the table stays.
- A switched-off server still starts or connects in the Session's process, and its status still shows.
- The choices apply to Sessions this app starts, headless and terminal, not to `claude` run elsewhere.
- A saved status can be old. A server connected elsewhere stays off until the app sees a newer one.
- A tool list is only known while its server is connected.
- claude.ai lists every connector of the account, also ones never connected; they're under Not active.
- `mcp_authenticate` is hidden and can change without notice (risk accepted as in ADR 0045). A failure shows on the row.
- ❔ Not verified: deny rules in Bypass mode, and `--allowedTools` with a real MCP call (review-notes).

## Replaces / alternatives considered

- **Switches per Session with a folder default for new ones** (ADR 0133, built first): complexity without value.
- **A sticky last change** instead of a folder's state: something changes behind the user's back.
- **A Connectors button beside the composer's +** (ADR 0133), alone or shown only while the card is hidden: the card already says where and with what a Session
  runs, and its chip shows the count without opening anything.
- **Sign In in the popover, with every server listed** (ADR 0129): long, and most claude.ai connectors stay without a sign-in on purpose.
- **A status check at launch:** a `claude` per folder that nobody asked for, about 150 MB each; the saved, shared status gives the same result.
