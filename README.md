# SmolCode

A native macOS app for your Claude Code sessions. It wraps the real `claude` CLI, so your auth, tools, hooks,
skills, plugins and MCP servers work exactly as you set them up, and it uses far less memory than the
official desktop app.

## Why

What we didn't like in the official Claude Code desktop app:

- **A `claude` process for every open session.** Each one takes 100–250 MB and stays alive until you
  archive the session. Ten open sessions can cost gigabytes.
- **Even reading needs a process.** You can't look at an old session without starting `claude` for it,
  though most open sessions are only being read.
- **It's a web app, not a Mac app.** It doesn't use the system's own controls, and the memory cost comes
  with it.
- **It's hard to tell which session needs you.** With several sessions across several repos, it's easy to
  miss one waiting on an approval, or lose track of what happened while you were away.

## The idea in one picture

```
   you browse  ──►  app reads ~/.claude/projects/*.jsonl      (no claude process needed)
   you type    ──►  app runs `claude -p` for that session     (process only while working)
                         │
                         └─► claude writes the .jsonl ──► app shows it
```

- **Reading never starts a process.** Every session Claude Code ever ran is already saved as a `.jsonl`
  file. The app reads those files directly, and never writes anything under `~/.claude`.
- **A `claude` process runs only while a session is being worked on**, and the app stops it after 5 idle
  minutes.
- **Attention first.** Each session shows whether it needs you, is working, or is done and not yet
  reviewed, and opening one starts with what changed since you last looked.

The full walkthrough (the transcript files, the headless protocol, approvals, hooks, process control and
billing) is in [How it works](docs/architecture/how-it-works.md).

## Requirements

- macOS 26 or later.
- The `claude` CLI, installed and signed in.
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

`scripts/make-release` writes `dist/SmolCode-<version>.dmg`: a Release build for Apple silicon and Intel,
ad-hoc signed, with an Applications shortcut and `scripts/release/Read Me First.txt`.
It isn't notarized (no paid developer account, ADR 0081), so whoever installs it opens it once with System
Settings › Privacy & Security › **Open Anyway**. Bump `MARKETING_VERSION` in Xcode before sharing a new
version.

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
