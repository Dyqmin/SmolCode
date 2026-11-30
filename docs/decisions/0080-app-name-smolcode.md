---
number: 0080
title: The app is named SmolCode, bundle ID com.dominikdonoch.SmolCode; data from the placeholder identity is carried over once
status: accepted
date: 2026-11-30
decided-by: "@Dyqmin"
affects: [CLAUDE.md, README.md, docs/product/vision.md, docs/product/glossary.md, docs/architecture/overview.md, docs/architecture/process-lifecycle.md, docs/architecture/runners.md, docs/architecture/layouts.md]
---
## Decision

- The app's name is **SmolCode**, replacing the placeholder `AppName` (ADR 0001). The working name becomes
  the real one.
- Bundle ID `com.dominikdonoch.SmolCode` (was `com.dominikdonochpersonalteam.AppName`). The package is
  `Packages/SmolCodeKit`, the entry point `SmolCodeApp`.
- `AppIdentity`: Marker `SMOLCODE_SESSION`, support folder `~/Library/Application Support/SmolCode`.
- Earlier identities stay listed in `AppIdentity` (`legacy…`), and the app carries their data over once at
  launch (`LegacyIdentityMigration`): the old support folder is moved if the new one doesn't exist, the old
  bundle ID's settings are copied (keys already set win), and the audit matches old Markers too.
- Old ADRs keep the name they were written with.

## Why

@Dyqmin chose to keep the working name before sharing builds with friends. The bundle ID has to be final
before the first copy goes out: changing it later loses everyone's settings and macOS permissions
(microphone, speech).

## Replaces / alternatives considered

- **A new name** (Smol, Nudge, Perch): considered; the working name is already in the project and folder
  names. Names with "Claude" were avoided: it's Anthropic's trademark.
- **`io.github.dyqmin` as the bundle prefix:** declined for `com.dominikdonoch`.
- **No migration:** simpler, but the developer's own Sections, Layouts and settings would be lost, and
  processes started by the old build would escape the audit until they exit.
- Cost: macOS permissions (microphone, speech recognition) are per bundle ID and are asked again once.
