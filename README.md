# SmolCode

A native macOS app for your Claude Code sessions. It wraps the real `claude` CLI, so your auth, tools, hooks,
skills, plugins and MCP servers work exactly as you set them up, and it uses far less memory than the
official desktop app.

## Why

What I didn't like in the official Claude Code desktop app:

- **A `claude` process for every open session.** Each one takes 100–250 MB and stays alive until you
  archive the session. Ten open sessions can cost gigabytes.
- **Even reading needs a process.** You can't look at an old session without starting `claude` for it,
  though most open sessions are only being read.
- **It's a web app, not a Mac app.** It doesn't use the system's own controls, and the memory cost comes
  with it.
- **[Mods](https://code.claude.com/docs/en/plugins/mods/overview) were not sufficient for me.**
- **Old sessions are hard to search.** There's no quick way to look through old sessions and check what's in
  them, and an archived session can't be read without unarchiving it first.
- **One Claude account at a time.** A company and a private account can't live side by side; switching
  means logging out and in again. SmolCode gives each Workspace its own account instead.

## The idea in one picture

```
   you browse  ──►  app reads ~/.claude/projects/*.jsonl      (no claude process needed)
   you type    ──►  app runs `claude -p` for that session     (process only while working)
                         │
                         └─► claude writes the .jsonl ──► app shows it
```

- **Reading never starts a process.** Every session Claude Code ever ran is already saved as a `.jsonl`
  file. The app reads those files directly, and never writes anything under `~/.claude` (or any other
  account's config folder).
- **A `claude` process runs only while a session is being worked on**, and the app stops it after 5 idle
  minutes.
- **Attention first.** Each session shows whether it needs you, is working, or is done and not yet
  reviewed, and opening one starts with what changed since you last looked.

The full walkthrough (the transcript files, the headless protocol, approvals, terminal status, process control
and billing) is in [How it works](docs/architecture/how-it-works.md).

## Features

Ported from the desktop app:

- **Sessions:** Workspaces with collapsible Sections, new Sessions that pick their folder, branch (switch in
  place or a new worktree) and model in the composer, forks grouped under the original (Fork Session, Fork
  from here), side chats (`/btw`, ⌘;).
- **Transcript:** step groups with a live running step, the Task list, Markdown replies you can select and
  copy across paragraphs, code and tables, syntax highlighting for 200+ languages (VS Code's grammars, through
  giallo), and visuals from the visualize tool.
- **Approvals, questions and plans:** inline approval cards, a question card one question at a time, plan
  mode (`/plan`) with comments on the plan.
- **Composer:** slash commands, skills and custom commands, prompt history, mode, model and effort, shell
  mode (`!`), dictation.
- **Messages:** copy, fork, rewind and edit from a hover bar.
- **Changes:** every file a Session edited, as a diff, a tab per file.
- **Usage:** context with a breakdown, plan limits (5 hours and week), the prompt cache timer.
- **Remote Control** with a link and a QR code, and **per-Session MCP servers**.

Beyond the desktop app:

- **Session search** (⌘K) across every Session on the machine, with a transcript preview.
- **Attention states** on every Session (needs you, working, done but not reviewed), a jump to the next one
  that needs you, and optional sounds.
- **An embedded terminal** for the same Session, for terminal-only commands.
- **Accounts per Workspace:** a company and a private Claude account side by side, both logged in. Each
  Account is a CLI config folder (`CLAUDE_CONFIG_DIR`, e.g. `~/.claude-private`); a Workspace's Sessions run
  under its Account, and the default is your usual `~/.claude`. Log in from the Workspace editor; a login
  from the environment (`ANTHROPIC_API_KEY` and the like) is flagged, since it overrides every Account.
- **Themes:** presets in light and dark.

Planned:

- Worktrees for existing Sessions
- Native editors for `/mcp`, `/hooks`, `/agents`, `/permissions` and `/memory`
- The diff view switching between a Session's own edits and the whole git working tree
- CLI shortcuts (Shift+Tab, ↑ recall) as remappable bindings
- A mod runtime
- A task queue, per-repo done-checks and automations

The full plan is in the [roadmap](docs/product/roadmap.md).

## Requirements

- macOS 26 or later.
- The `claude` CLI, installed and signed in (each extra Account logs in once, from the Workspace editor).
  Terminal Sessions show their state with CLI 2.1.326 or later.
- A Claude **subscription**. API-key setups aren't supported. `claude -p` currently draws from your
  subscription limits; see [Billing](docs/architecture/how-it-works.md#5-billing).

## Building from source

```sh
cd Packages/SmolCodeKit && swift build && swift test
xcodebuild -project SmolCode.xcodeproj -scheme SmolCode -destination 'platform=macOS' build
```

Or open `SmolCode.xcodeproj` in Xcode. SwiftTerm ships a build-tool plugin; Xcode asks you to trust it once
(**Trust & Enable**).

## Sharing a build

`scripts/make-release` writes `dist/SmolCode-<version>.dmg`: a Release build for Apple silicon and Intel with
an Applications shortcut and `scripts/release/Read Me First.txt`, plus the update zip and `appcast.xml` that
Sparkle reads (ADR 0127). It's signed with a self-signed certificate (once per machine:
`scripts/setup-release-signing`) and isn't notarized (no paid developer account), so whoever installs it opens the
first version once with System Settings › Privacy & Security › **Open Anyway**. Later versions arrive in the app:
**SmolCode › Check for Updates…**, or automatically once allowed. Releases follow Semantic Versioning; set the version with
`scripts/bump-version X.Y.Z` (see Versioning in [`CLAUDE.md`](CLAUDE.md)). What changed in each version is in
[`CHANGELOG.md`](CHANGELOG.md), generated from the commits.

## Contributing

Start with [`CLAUDE.md`](CLAUDE.md): the principles, code layout, commit format and rules apply to people
and to Claude Code alike.

| Where | What |
|---|---|
| `SmolCode/` | The Xcode app target; only hosts the UI module |
| `Packages/SmolCodeKit/` | All code, one module per area (`ReadModel`, `SessionIndex`, `Runners`, `Processes`, …) |
| [`docs/product/`](docs/product/) | What we build and why; [roadmap](docs/product/roadmap.md) |
| [`docs/architecture/`](docs/architecture/) | How each part works |
| [`docs/decisions/`](docs/decisions/INDEX.md) | One file per decision (ADR) |
| `scripts/check-docs` | Checks the docs are consistent |
| `scripts/make-fixtures` | Generates the synthetic test data (real transcripts never go in the repo) |
| `scripts/sim/`, `scripts/fake-claude` | A CLI simulator that replays recorded `claude -p` turns for tests |

## License

[MIT](LICENSE). The syntax highlighter includes third-party code under other licences, among them giallo (EUPL-1.2)
and the grammars it runs; see
[THIRD-PARTY-NOTICES.txt](Packages/SmolCodeKit/Sources/Highlighting/Resources/THIRD-PARTY-NOTICES.txt), which also
ships inside the app.
