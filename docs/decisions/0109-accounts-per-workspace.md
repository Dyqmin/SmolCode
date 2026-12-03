---
number: 0109
title: Accounts per Workspace through CLAUDE_CONFIG_DIR, with a Default Account on ~/.claude
status: accepted
date: 2026-12-03
decided-by: Claude, accepted by "@Dyqmin"
affects: [docs/product/glossary.md, docs/architecture/workspaces.md, docs/architecture/read-model.md, docs/architecture/runners.md, docs/architecture/process-lifecycle.md, docs/architecture/commands.md, docs/architecture/cli-facts.md]
---
## Decision

An **Account** is a name and a CLI config folder. Each Workspace uses one Account; every `claude` the app
spawns for it gets that folder as `CLAUDE_CONFIG_DIR`. The CLI keeps logins, transcripts, settings, MCP
servers and plugins per config folder (cli-facts, "Config folders and accounts"), so one Account can be
private and another the company's, both logged in at once.

- **Default Account.** There is always an Account named "Default Account": the variable unset, so the CLI
  uses `~/.claude` as it does in a plain terminal. It can't be removed. Every Workspace starts on it, and
  existing Workspaces are moved onto it by the migration. It is *not* `CLAUDE_CONFIG_DIR=~/.claude`: the CLI
  keeps the login per config path string, so setting the variable to the default folder may not find the
  default login.
- **Other Accounts** store an absolute path exactly as the user picked it: tilde expanded (the CLI doesn't
  expand `~`), otherwise not standardized, not symlink-resolved, no trailing slash added or removed. The CLI
  uses the string as given.
- **Model.** `account(id, name, configDir NULL)` and `workspace.accountId` in the index database (user data,
  like Workspaces). `configDir NULL` is the Default Account.
- **A Session's Account is where its transcript is**, not its Workspace's: the root that holds its JSONL. It
  always runs, resumes, forks, rewinds and side-chats under that Account (`--resume` only finds Sessions in
  the current config folder). The Workspace's Account only picks the Account of new Sessions. A Session filed
  in a Workspace of another Account shows its Account on the Session card. The Workspace card names the
  Workspace's Account unless it is the Default Account.
- **Spawning.** The child environment drops any inherited `CLAUDE_CONFIG_DIR`, then sets the Account's
  (nothing for the Default Account). This also fixes the app reading `~/.claude/projects` while children
  wrote elsewhere when the app was started from a shell that had the variable set.
- **Reading.** The index watches and reads `<configDir>/projects` of every Account. Transcript paths,
  `.claude.json` (MCP servers; `~/.claude.json` for the Default Account, `<configDir>/.claude.json`
  otherwise), the live sessions folder (session lock), and user-scope commands, skills and plugins are all
  taken from the Session's or Workspace's Account. Plan usage is kept per Account (two subscriptions have
  two sets of limits) and shows the current Workspace's.
- **Never written.** Principle 2 covers every Account's config folder, not only `~/.claude`. A new Account's
  folder is chosen in the system open panel, where the user can create it; the CLI fills it at its first run.
  Removing an Account removes only our row (its Workspaces go back to the Default Account); its folder and
  login stay, and the sheet says so.
- **Login.** The app never touches the Keychain. Status is `claude auth status --json` (exit 0 when logged
  in; it names the method, email and organization), run on the user's request, never on viewing
  (principle 1). Log In opens Terminal running `claude auth login` with the Account's folder: the CLI's own
  login, in front of the user (an embedded terminal is built for Sessions, not one-off commands).
  A headless turn that fails with `error: "authentication_failed"` shows "Not logged in" with Log In for
  that Account.
- **Credentials from the environment** (`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, Bedrock and Vertex
  variables) win over every Account's stored login. The status shows the method the CLI reports
  (`api_key`, `oauth_token`, `third_party`), so an override is visible instead of silent.

## Why

People use one machine for a private and a company subscription, and work must not go through the private
login by accident. `CLAUDE_CONFIG_DIR` is how the CLI separates them; a GUI app doesn't see shell aliases or
direnv, so it has to set the variable itself, and per Workspace is where the user already groups work.
Tying a Session to the folder its transcript lives in follows the CLI: history doesn't cross config folders.

## Not chosen

- **Account per Section or per Session:** finer than needed; a Workspace is the unit of "private vs work".
- **Reading the Keychain to show login state:** the entry naming is undocumented; `claude auth status` is the
  CLI's own answer.
- **Creating and seeding Account folders (symlinking settings, skills):** that writes into a config folder;
  sharing setup between Accounts stays the user's choice, done outside the app.
