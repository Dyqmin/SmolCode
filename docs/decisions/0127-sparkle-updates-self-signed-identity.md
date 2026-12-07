---
number: 0127
title: Updates through Sparkle 2 from GitHub Releases; releases signed with a stable self-signed identity
status: accepted
date: 2026-12-07
decided-by: "@Dyqmin"
affects: [CLAUDE.md, README.md, docs/architecture/overview.md]
---
## Decision

Supersedes ADR 0081. What stays from it: a Release build for arm64 and x86_64, no Developer ID and no
notarization, a disk image with an Applications shortcut and `Read Me First.txt`, and Open Anyway on the first
install. What changes:

- **Updates: Sparkle 2** (SPM, `from: 2.10.1`), used by AppUI (`Updates.swift`, `AppUpdater`). The feed is
  `SUFeedURL` in `SmolCode/Info.plist` (merged into the generated Info.plist):
  `https://github.com/Dyqmin/SmolCode/releases/latest/download/appcast.xml`. Each release attaches its own
  `appcast.xml` with one item, the new version, so every older version goes straight to the newest. The update is
  a zip of the app (`ditto --keepParent`), its EdDSA signature checked against `SUPublicEDKey`. The appcast's
  release notes are the version's `CHANGELOG.md` section (Markdown, without commit links).
- **Asking first:** Sparkle's default. Nothing is checked until the user says yes to "Check for updates
  automatically?", which Sparkle asks on the second launch. "Check for Updates…" (app menu, after About) always
  works. Settings › Updates has "Check for updates automatically" (daily) and "Download and install updates
  automatically" (installs on quit). A check is one HTTPS request to GitHub and sends nothing else.
- **Only the real app updates itself:** the updater starts only in non-Debug builds whose bundle ID is
  `AppIdentity.bundleIdentifier` and whose Info.plist has both keys. Scratch and perf copies (another bundle ID)
  never offer to replace themselves; `updatesInScratchBuild` (UserDefaults) turns it on in a scratch copy, for the
  end-to-end test.
- **Signing: one self-signed certificate**, "SmolCode Release Signing", in the release machine's login keychain,
  made once by `scripts/setup-release-signing` (which also creates the EdDSA key with Sparkle's `generate_keys`
  and writes `SUPublicEDKey`). `scripts/release/sign-app` re-signs Xcode's ad-hoc build inside out (Sparkle's
  XPC services, Autoupdate, Updater.app, the framework, the app), without entitlements, so the build's
  `get-task-allow` is dropped. The designated requirement becomes `identifier … and certificate leaf = H"…"`,
  the same for every version.
- `scripts/make-release` now writes `dist/SmolCode-X.Y.Z.dmg`, `dist/SmolCode-X.Y.Z.zip` and `dist/appcast.xml`;
  the GitHub release attaches all three. No other release may become GitHub's "latest" (the GialloFFI release
  already uses `--latest=false`), or the feed URL would point at a release without an appcast.

## Why

Friends had to download and drag in every version, click Open Anyway again each time, and grant microphone and
speech permission again (ADR 0081's costs). Sparkle needs no paid developer account: it trusts the EdDSA key, not
Apple's notarization. It installs the update itself and releases it from quarantine, so Open Anyway is needed only
for the first install. The ad-hoc signature changed with every build, so macOS treated every version as a new
app for permissions. A stable certificate keeps the designated requirement, and with it the permissions. It's free,
it carries no Apple ID, and Gatekeeper treats it like ad hoc.

Checked end to end on 2026-12-07 with two scratch builds (separate bundle ID, a throwaway certificate and key,
the feed served from 127.0.0.1): 0.0.1 found 0.0.2, downloaded it, installed it on quit; the new copy verified,
kept the same designated requirement and had no quarantine attribute. An update signed with another EdDSA key
was downloaded and rejected.

Sparkle accepts an update if either the EdDSA signature or the code signature matches the installed app. A lost
key can therefore be rotated as long as the other one is kept (the setup script tells you to back up both).
Losing both means everyone installs the next version by hand.

## Replaces / alternatives considered

- **ADR 0081's ad-hoc signing:** permissions reset on every version, and Sparkle couldn't use code signing as
  a second anchor.
- **Homebrew cask:** the main cask repository is dropping unnotarized casks, and Homebrew quarantines downloads,
  so Open Anyway would come back on every version.
- **Our own updater on the GitHub Releases API:** signature checks, swapping the running bundle and relaunching
  would all be ours to write and get right.
- **An appcast with every version, or on GitHub Pages:** history and delta updates aren't needed for a handful
  of friends; one item per release keeps the release one `gh release create`.
- **Developer ID + notarization:** still the better path once there's a paid account; the identity in `sign-app`
  is then the only thing that changes (plus Hardened Runtime and `notarytool`).
- Not verified yet: installing into `/Applications` on a friend's Mac. The test installed into a scratch folder.
  macOS's App Management protection could ask once to let the app update itself; Sparkle shows that error with
  instructions if so.
