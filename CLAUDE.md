# SmolCode

A native macOS app (Swift) that wraps the `claude` CLI: a lighter alternative to the Claude Code desktop
app. Bundle ID `com.dominikdonoch.SmolCode` (ADR 0080).

## Docs
- `docs/product/` — what we build and why. Glossary terms are binding; use them exactly in docs and code.
- `docs/architecture/` — how the system works now. Read the relevant sections before changing a subsystem.
- `docs/decisions/` — one ADR per decision. Search `INDEX.md` for the topic first.

When a choice is made or reversed: add an ADR (supersede, never rewrite, old ones), update every doc listed
under `affects` in the same change, and update `INDEX.md`. Run `scripts/check-docs` before finishing.
In ADR `decided-by`, people are named by GitHub handle: `"@Dyqmin"` (quoted, since YAML can't start a value
with `@`) or `Claude, accepted by @Dyqmin`.
A shared feature has one ADR for all harnesses. When another harness gets it, add what's new as a bullet to that ADR, and how the
harness does it to `runners.md` and its facts file; no new ADR. Features should work the same whatever the harness.
The exception to "never rewrite": a change that only extends or refines an ADR's decision goes into that ADR, dated, not into a new one. An ADR
that turns out to be such a change is folded into its parent and deleted; the parent names its old number ("was ADR NNNN"), and references
in docs and code move to the parent. A decision that is reversed still gets a new ADR; when only a part is, the old one gets a "Changed since" line.

Facts about the CLI (flags, JSONL format, file locations) are in `docs/architecture/cli-facts.md`, each with
the CLI version it was checked against. Check a fact there before relying on it, and record new ones there.

## Reading code and docs
Everything read stays in the context and is paid for again on every later call.
- Files over about 400 lines: list the declarations (or headings) first, then read the whole function, type or section you
  need, usually 100–200 lines. Read more whenever an edit depends on it: a correct edit matters more than a short read.
- Keep one command's output under about 12,000 characters. Don't chain several large reads into one command.
- A broad question across many files goes to an Explore subagent that returns paths, line numbers and signatures. Read the
  code you will edit yourself.

## Core principles
1. Viewing spawns zero processes. A `claude` process exists only while a Session is actively run.
2. The JSONL transcript is the Read model. **Never write to `~/.claude`** or any Account's config folder (ADR 0109):
   not transcripts, not settings, nothing. The same goes for Codex's `~/.codex` (ADR 0213).
3. Unidirectional data flow: state flows down from the JSONL, intents flow up to the process.
4. Attention-first UI: protect the user's attention and their ability to resume.
5. Native and calm: system components, one shared spring, no attention-seeking motion.
6. No rewrites later: anything meant to be extensible is a registry or data from day one.

## Code layout
- `SmolCode/` — the Xcode app target. It only hosts `AppUI`; don't add logic here.
- `Packages/SmolCodeKit/` — all code, one module per subsystem. Each module folder has a short `CLAUDE.md`
  pointing to its architecture doc. Modules depend downward only (see `docs/architecture/overview.md`).
- `scripts/check-docs` — the docs validator (`--fix` regenerates `docs/decisions/INDEX.md`).
- `scripts/git-hooks/` — the commit-msg hook; `git config core.hooksPath scripts/git-hooks`.
- `scripts/bump-version` — sets the release version and build number and regenerates `CHANGELOG.md` (see Versioning).
- `scripts/release-notes` — GitHub release notes for a tag (git-cliff, `cliff.toml`).
- `scripts/make-release` — the release: `dist/SmolCode-<version>.dmg` (first install), `.zip` and `appcast.xml`
  (Sparkle updates), signed with the self-signed release identity, not notarized (ADR 0127). Needs
  `scripts/setup-release-signing` once per machine (certificate + Sparkle EdDSA key in the login keychain; back
  both up). `scripts/release/` holds its parts (`sign-app`, `make-appcast`, `sparkle-bin`).
- `Packages/SmolCodeKit/Rust/GialloFFI` — the syntax highlighter's Rust side (giallo, ADR 0111), a binary target:
  `scripts/build-giallo` builds it locally (needs Rust; also regenerates the licence notices), `scripts/publish-giallo N`
  publishes it as a release zip and points `Package.swift` at it. Building the app needs no Rust; never commit the
  xcframework.
- `scripts/desktop-tool` — what the desktop app tells Claude about one of its tools (definition, results, real
  calls), read from local transcripts; the spec when porting one (runners.md, "Porting a desktop app tool").
- `scripts/make-fixtures` — regenerates the synthetic test fixtures (`Packages/SmolCodeKit/Tests/Fixtures`).
  Never put real transcripts in the repo; extend the generator instead.
- `scripts/sim/` — the CLI simulator: the harness profile (the only Claude-specific description outside the
  app), recorder, and `schema/` (committed, content-free schema and skeletons); `scripts/fake-claude` replays,
  `scripts/record-claude` records, `scripts/check-claude-drift` compares. Real recordings
  (`scripts/sim/recordings`) are gitignored and never committed; `scripts/sim/derive-schema` derives the public
  files from them, privacy-checked (`RecordingPrivacyTests`).

## Build and test
```sh
cd Packages/SmolCodeKit && swift build          # all modules
cd Packages/SmolCodeKit && swift test           # unit tests (Swift Testing) + MemoryTests (XCTest)
xcodebuild -project SmolCode.xcodeproj -scheme SmolCode -destination 'platform=macOS' build   # the app
scripts/check-docs                              # docs consistency
```
Live transcript behavior (streaming, scrolling) is tested against `scripts/fake-claude`, which replays
real `claude -p` turns: local recordings, else the committed skeletons (ADR 0076, 0077), with the scroll trace and
`scripts/scroll-trace-check` (runners.md, "Testing the live transcript").
```sh
scripts/sim/selftest                            # replayer + skeletons (+ local recordings) + privacy, no model call
scripts/dev/perf compare main .                 # performance: Release builds of two refs, same fixtures, one table
scripts/check-claude-drift                      # one real turn: does the installed CLI still match the schema?
scripts/record-claude --all                     # re-record every scenario locally (6 real turns)
scripts/sim/derive-schema                       # refresh the committed schema + skeletons from local recordings
```
SwiftTerm ships a build-tool plugin; Xcode asks you to trust it once (Trust & Enable).

## Commits
Conventional Commits: `<type>(<scope>): <imperative summary>`, at most 72 characters, no final
period, then a blank line and a body with the detail (what, why, docs touched) and `Refs: ADR NNNN` when the
commit carries an ADR. Types: `feat fix perf refactor docs test build ci chore`. Scopes: `transcript sidebar
composer search attention layouts commands runners read-model index processes dictation git files highlighting
diagnostics sim perf release adr`. Example: `fix(transcript): keep the end pinned when side chat markers arrive`.
`scripts/git-hooks/commit-msg` enforces it; enable it per clone with `git config core.hooksPath scripts/git-hooks`.
Never bypass it with `--no-verify`.

## Versioning
Semantic Versioning, `MAJOR.MINOR.PATCH`, set as `MARKETING_VERSION`; tags are `vX.Y.Z`. The version changes
only when a release is cut, never per commit. Before 1.0.0, bump MINOR when the release has any `feat` or a
breaking change (data the app stores, settings, a required CLI or macOS version), PATCH when it has only
`fix` / `perf`. Going to 1.0.0 is Dominik's call. To cut a release: `scripts/bump-version X.Y.Z` (also adds
1 to the build number, `CURRENT_PROJECT_VERSION`, and regenerates `CHANGELOG.md` with git-cliff from
`cliff.toml`), commit those two files alone as `chore(release): X.Y.Z`, tag that commit `vX.Y.Z`, run
`scripts/make-release`, then `scripts/release-notes X.Y.Z [highlights.md] > notes.md` (a short hand-written
highlights paragraph, the release's changelog section, the Open Anyway install steps) and
`gh release create vX.Y.Z dist/SmolCode-X.Y.Z.dmg dist/SmolCode-X.Y.Z.zip dist/appcast.xml --title "SmolCode X.Y.Z"
--notes-file notes.md`. The installed apps read the appcast of GitHub's latest release, so every app release
must carry `appcast.xml`, and any other release (e.g. GialloFFI) is created with `--latest=false`.
The changelog lists `feat`, `fix` and `perf` commits as `**scope:** subject`, so write those subjects for
users. A commit whose change is undone before a release goes in `.cliffignore` (its full SHA), so the changelog
doesn't list it. Only cut, tag or publish a release when asked.

## Rules
- Unit tests use Swift Testing. Memory tests use XCTest (`XCTMemoryMetric`), in `MemoryTests`.
- Minimum macOS 26 (ADR 0022). Use Liquid Glass APIs directly; anything newer than 26 needs `if #available`.
- Swift 6 language mode in the package. Keep UI-facing types `@MainActor`; keep value types `Sendable`.
- The UI adapts to `StrategyCapabilities`, never to a concrete Runner type.
- Decoding the JSONL is lenient: unknown data becomes an "unsupported" entry, never an error.
- The app name lives only in `AppIdentity` (AppCore), the bundle ID, and the package and folder names.
  Use `AppIdentity` in code; never hard-code the name or `SMOLCODE_SESSION`.
- Headless (`claude -p`) is the main mode (ADR 0027). Any problem found with it (billing, missing features vs
  the TUI, hidden or changed flags, approvals, process lifetime, stream ↔ JSONL mismatches) must be reported to
  Dominik explicitly and recorded in `cli-facts.md`, never silently worked around.
- Use `--no-session-persistence` (or an isolated `CLAUDE_CONFIG_DIR`) for any CLI probe, so probes don't
  create transcripts.
- An App tool that has a desktop app counterpart starts from the desktop app's definition, never from scratch:
  `scripts/desktop-tool <name>` first, then every rule carried over (runners.md, "Porting a desktop app tool").
