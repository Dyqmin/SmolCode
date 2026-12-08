---
name: release
description: Cut a SmolCode release end to end - pick the version from the commits since the last tag, bump it, regenerate CHANGELOG.md with git-cliff, commit and tag, build the DMG plus the Sparkle update (zip and appcast.xml), write the notes and publish the GitHub release that installed apps update from. Use when Dominik asks to cut, tag or publish a release (e.g. "release 0.3.0", "cut a release", "/release"). Never on your own initiative.
---

# Release

The rules are in `CLAUDE.md` ("Versioning"); this is the procedure. A release is outward-facing: run it
only when Dominik asked for one in this conversation, and stop at the first failing step.

## 1. Check the starting point

```sh
git status --short            # must be empty
git branch --show-current     # must be main
git fetch origin && git status -sb   # main must not be behind origin/main
command -v git-cliff gh       # both installed (brew install git-cliff gh)
security find-identity -p codesigning | grep -q '"SmolCode Release Signing"' && echo cert-ok   # identity + key
# The keychain's Sparkle key must be the one the shipped apps trust (Info.plist), or no one can update:
[ "$("$(scripts/release/sparkle-bin)"/generate_keys -p)" = "$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" SmolCode/Info.plist)" ] && echo key-ok
git describe --tags --abbrev=0 --match 'v[0-9]*'   # the last release
```

Anything off (dirty tree, other branch, behind, missing tool, no certificate, key missing or different): say
so and stop. The certificate and key come from `scripts/setup-release-signing`, which Dominik runs himself
(keychain prompts); on a new Mac he restores both from his password manager instead (ADR 0127). Never generate
a new key or certificate to get past this: installed apps would stop accepting updates. (`sparkle-bin` needs
Sparkle downloaded: `cd Packages/SmolCodeKit && swift build` first if it says so.)

## 2. Pick the version

List what the release contains: `git log --format='%h %s' <last tag>..HEAD`.

- Before 1.0.0: **MINOR** if there is any `feat`, a `!` / `BREAKING CHANGE`, or a breaking change in data the
  app stores, settings, or a required CLI or macOS version (a new index migration counts); otherwise
  **PATCH** when there are only `fix` / `perf`.
- Nothing but `docs`, `chore`, `test`, `build`, `ci`, `refactor` since the last tag: there is nothing to
  release; say so and stop.
- Going to 1.0.0 is Dominik's call only.
- If Dominik named a version, use it, but say so if it disagrees with these rules.

Preview the notes before changing anything: `git-cliff --unreleased --tag vX.Y.Z --strip header`. If a
`feat` / `fix` / `perf` subject reads badly to users, point it out (history isn't rewritten for it).

## 3. Verify

```sh
cd Packages/SmolCodeKit && swift build && swift test
scripts/check-docs
```

Any failure stops the release; report it with the output.

## 4. Bump, commit, tag

```sh
scripts/bump-version X.Y.Z    # MARKETING_VERSION, build number + 1, CHANGELOG.md
git diff --stat               # only SmolCode.xcodeproj/project.pbxproj and CHANGELOG.md
git commit -am "chore(release): X.Y.Z" -m "Bumps the version to X.Y.Z and the build number; adds the X.Y.Z section to CHANGELOG.md."
git tag vX.Y.Z
```

The release commit carries only those two files. Never `--no-verify`.

## 5. Build

```sh
scripts/make-release          # ~4 min; dist/SmolCode-X.Y.Z.dmg, .zip and dist/appcast.xml (ADR 0127)
```

Run it with a long timeout. macOS may ask once to let `codesign` or `sign_update` use the keychain; that needs
Dominik. Then check what installed apps will get, since a bad update can't be taken back from someone who
installed it:

```sh
grep -E "shortVersionString|sparkle:version|enclosure" dist/appcast.xml
#   X.Y.Z, the new build number (greater than the last release's),
#   url=".../releases/download/vX.Y.Z/SmolCode-X.Y.Z.zip" and a sparkle:edSignature
"$(scripts/release/sparkle-bin)"/sign_update --verify dist/SmolCode-X.Y.Z.zip \
  "$(sed -nE 's/.*sparkle:edSignature="([^"]+)".*/\1/p' dist/appcast.xml)" && echo signature-ok
ditto -x -k dist/SmolCode-X.Y.Z.zip <scratchpad>/zipcheck && \
  codesign -d -r- <scratchpad>/zipcheck/SmolCode.app 2>&1 | grep 'certificate leaf'   # the release identity
```

Also check that the script printed `x86_64 arm64`. Any of these off: stop before pushing anything (see "If something fails midway").

## 6. Notes

Write a short highlights paragraph (one to three sentences, for users: what's new and why it matters) to a
file in the scratchpad, then:

```sh
scripts/release-notes X.Y.Z <scratchpad>/highlights.md > <scratchpad>/notes.md
```

Read `notes.md` before publishing: highlights, the `## [X.Y.Z]` section from the changelog, the install steps.
The same changelog section (without commit links) is already in `appcast.xml`: it's what Sparkle shows in the
update window, so the highlights paragraph only goes on GitHub.

## 7. Publish

```sh
git push origin main vX.Y.Z
gh release create vX.Y.Z dist/SmolCode-X.Y.Z.dmg dist/SmolCode-X.Y.Z.zip dist/appcast.xml \
  --title "SmolCode X.Y.Z" --notes-file <scratchpad>/notes.md
gh release view vX.Y.Z        # DMG, zip and appcast.xml attached, the notes render
curl -sL https://github.com/Dyqmin/SmolCode/releases/latest/download/appcast.xml | grep X.Y.Z   # the feed apps read
```

The release must be GitHub's "latest" (the default): installed apps read the latest release's `appcast.xml`.
Never pass `--prerelease` or `--latest=false` for an app release; any other release (GialloFFI) must pass
`--latest=false`, or it hides the feed.

## 8. Report

The release URL, the version and why (MINOR / PATCH), the commit and tag, that the feed URL serves X.Y.Z, and
anything skipped or odd.

## If something fails midway

- Before the push: undo locally (`git tag -d vX.Y.Z`, `git reset --hard HEAD~1` for the release commit only,
  after checking that HEAD is that commit), fix, and start again from step 3.
- After the push: don't move or delete a published tag. Fix forward with a PATCH release, or edit the
  notes with `gh release edit vX.Y.Z --notes-file …`, and tell Dominik.
- A wrong or missing `appcast.xml` (the zip itself is fine): fix it and replace it in place,
  `gh release upload vX.Y.Z dist/appcast.xml --clobber`, then check the feed URL again.
- A broken app already in the feed: publish a fixed PATCH release quickly; apps that still update replace it.
  If the broken build can't update itself, its users must install the next DMG by hand: say so in the notes.
