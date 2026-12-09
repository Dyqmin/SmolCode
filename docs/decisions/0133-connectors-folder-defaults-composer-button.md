---
number: 0133
title: Connectors — per-Session switches with an explicit folder default, a composer button, a card row, and a saved status
status: superseded by 0134
date: 2026-12-09
decided-by: Claude, accepted by "@Dyqmin"
affects: [docs/product/glossary.md, docs/product/visual-design.md, docs/architecture/runners.md, docs/product/review-notes.md]
---
## Decision

Dominik chose option 4 of four (per Session only; sticky last change; per folder; per Session with an explicit
folder default), kept tool permissions per Account (ADR 0132), and asked for a more visible entry point, a row in
the Session card, and a way to not have to remember Check.

- **Name.** In the UI the MCP servers a Session can use are **Connectors** (glossary), like the desktop app,
  whatever they are underneath (a config file's MCP server, a plugin's, a claude.ai connector). "MCP server"
  stays the kind shown under each one, and in code (`MCP…` types).
- **Switches act on the Session; the folder has an explicit default for new Sessions.** A Session's own choice is
  stored even when it's "all". A Session with no choice of its own takes its folder's default (per folder and
  Account; app defaults `mcpFolderDefaults`), else all. The popover offers **Use for New Sessions in
  `<folder>`** when the Session's switches differ from the default. Saving a default first stores the old
  default as the own choice of every Session in that folder that had none, so no existing Session changes. A
  default is stored like a switch choice (`excluding` the ones off), so **a server added later is on**.
- **The button moves next to the composer's +** (round, like +, a small accent mark when some are off), replacing
  the top-bar button of ADR 0093. Its popover says what it is: "Connectors", "Tools Claude can use in this
  Session, from MCP servers and claude.ai", the status's age, **Refresh** (was Check), the switches, All /
  None / Manage…, and the footnotes.
- **The Session card gets a Connectors row** ("5 on", "4 of 6 on") that opens into the same switches, with
  Refresh and Manage…. Whether it's open is remembered.
- **The status needs no remembering:**
  - it's **saved** (`mcp-status.json` in the app's support folder: names, states, addresses without queries, tool
    lists; never a config) and read at launch;
  - its **Account-wide part** (claude.ai connectors, plugin servers) is shared by every folder of the Account:
    the newer of the folder's and the Account's wins;
  - it's **read from a Session's Claude once it starts** (after its servers settle), besides after turns
    (ADR 0131). Nothing is spawned for it.
  Refresh is for the very first time and after connecting something elsewhere.
- **No check at launch.** Starting a `claude` per folder at launch would spawn processes nobody asked for
  (principle 1, ADR 0003) at ~150 MB each; the saved, shared status gives the same result.

## Why

Per-Session switches keep Sessions independent (a task's switch never changes another task), and an explicit
default removes the repetition without anything changing behind the user's back. The top-bar plug was easy to
miss; the composer is where a Session's tools are chosen.

## Consequences

- The sheet is titled Connectors too; `/mcp` still opens it.
- A Session started from a folder default shows the "some are off" mark like any limited Session.
- A saved status can be stale: its age is shown, and Refresh or the next Session start updates it.
