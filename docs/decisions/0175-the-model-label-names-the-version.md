---
number: 0175
title: The model under the field always names the version, from the Account's model list, never "Default"; forks run on their Session's model
status: accepted
date: 2026-12-18
decided-by: "@Dyqmin"
affects: [docs/architecture/cli-facts.md, docs/architecture/commands.md, docs/architecture/workspaces.md, docs/product/visual-design.md]
---
## Decision

Amends ADRs 0060 and 0103 (what the model pill shows) and ADR 0039 (what a fork starts with).

- **The Account's model list.** At every headless start the app sends `initialize` (no fields) and `get_settings`
  (cli-facts, "Model list") and keeps the answer per Account in its own defaults (`AppModel.modelCatalogs`,
  `ModelCatalog`): each name `--model` takes with the model it runs as and the CLI's name for it, and the
  settings' `model`. No model call, nothing written under any config folder. A viewed Session spawns nothing; the
  list is the one the last start under that Account read.
- **The pill under the field** (`ModelName.label`) shows a model with its version, "Opus 5.5":
  - A chosen alias or ID: the model the list resolves it to (`opus` → "Opus 5.5", `opus[1m]` → "Opus 5.5 (1M)",
    `opusplan` → "Opus 5.5 Plan"). A full ID shows its own version. Without a list, or for a name it doesn't hold
    (`best`), the last reply's model when it's of the chosen family.
  - None chosen: the model the last reply came from, else what a process started without `--model` runs (the
    settings' model, else the list's `default`).
  - Never "Default": with nothing known (no reply, no list read yet under that Account) it says "Model".
- **The menu** names Opus, Sonnet and Haiku with the list's names and lines ("Opus 5.5"), and More models'
  `default` says which model it is ("The plan's default: Opus 5.5", or "Your settings' model: …").
- **Forks run on their Session's model**, as side chats do: the one chosen for it, else the one its replies came
  from (`AppModel.inheritModel`). Neither takes `<synthetic>`, the model a local command's reply (`/usage`) is
  recorded with.

## Why

- @Dyqmin saw "Opus" on one Session and "Opus 5.5" on its fork: the pill showed a chosen alias as typed and an
  unchosen Session's last reply as its full model. Both ran Opus 5.5. He asked for the version always, and never
  "Default", because the user can't know what the default is.
- The fork had no model of its own, so it ran on the default; a fork of a Sonnet Session would have run on Opus
  without saying so.
- The CLI resolves aliases per Account (the plan decides `default`, and newer models move `opus`), so a table
  in the app would go stale. Its own list is the source the TUI's `/model` uses.

## Replaces / alternatives considered

- **Only the last reply's model:** right for a Session that has replied, but not after switching, and nothing for a
  new Session.
- **A probe process at launch to read the list:** would spawn while only viewing (principle 1).
- **Reading the CLI's caches in `~/.claude.json`** (`additionalModelOptionsCache`, `orgModelDefaultCache`):
  internal and empty on this machine; the control channel's list is the published shape.
- **The menu built entirely from the list** (every entry, `overflow` under More models): left for later; the
  menu keeps `/model`'s names and only takes the list's names and lines.

## Not done yet

- The settings' model can come from a project's settings, so it is the one the last start read, whichever folder
  that was. A Session that has replied shows its own reply's model instead.
