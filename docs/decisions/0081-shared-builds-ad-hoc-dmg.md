---
number: 0081
title: Builds are shared as an ad-hoc-signed, un-notarized disk image made by scripts/make-release
status: superseded by 0127
date: 2026-11-30
decided-by: "@Dyqmin"
affects: [CLAUDE.md, README.md]
---
## Decision

- `scripts/make-release` builds Release for arm64 and x86_64, signs ad hoc (identity `-`), and writes
  `dist/SmolCode-<MARKETING_VERSION>.dmg` (gitignored) with the app, an Applications shortcut and
  `scripts/release/Read Me First.txt` (requirements, install, "Open Anyway").
- No notarization and no Developer ID: there's no paid Apple Developer account. Friends open each new
  version once via System Settings › Privacy & Security › Open Anyway.
- The script checks the signature is ad hoc and the image verifies; no updater yet (a new version is a new
  disk image).

## Why

@Dyqmin wants to share the app with friends and has no paid developer account. Ad-hoc signing beats the
free development certificate: that one also fails Gatekeeper elsewhere, and it embeds the developer's Apple
ID in every copy.

## Replaces / alternatives considered

- **Developer ID + notarization:** no warnings for friends, but needs the paid program ($99/year); the
  script can switch to it later (Hardened Runtime, the microphone entitlement, `notarytool`, stapling).
- **A .pkg installer:** nothing to install outside the app bundle.
- **A zip:** works, but no Applications shortcut or instructions next to the app.
- Cost: each version needs "Open Anyway" again, and macOS asks for microphone and speech permission again
  per version (an ad-hoc signature is tied to the exact build).
