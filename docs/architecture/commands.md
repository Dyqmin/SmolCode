# Commands, Picker and Chip

Module: `CommandSystem` (registry, discovery), with the Picker and Chip in `AppUI`. ADRs:
[0014](../decisions/0014-command-registry-terminal-fallback.md), [0027](../decisions/0027-headless-main-strategy-native-composer.md),
[0015](../decisions/0015-inline-picker-and-leading-chip.md).

## Registry

```swift
enum CommandHandler {
    case prompt(String)      // send as a message via the Runner
    case intent(AppIntent)   // new session, switch model, open view...
    case nativeView(ViewID)  // cost, context, MCP editor...
    case terminalFallback    // open the session in the terminal and run it there
}
```

Every command is a `CommandEntry` with: `name` (no slash; plugin commands are `plugin:name`), `summary`,
`argumentHint`, `source` (builtIn, custom, skill, plugin, app, mod), `scope` (user/project), and `handler`.

- Skills and custom commands run as `.prompt("/name args")`: the CLI expands them itself, in the TUI and in
  `-p` (verified, see [cli-facts](cli-facts.md)).
- **Every built-in CLI command starts as `terminalFallback`.** It runs only when the Session is idle: the
  Session switches to the terminal Strategy (between turns, visibly), and the command runs there. Port
  built-ins to native handlers one at a time (the porting list is in
  [requirements](../product/requirements.md)).
- Don't hard-code the built-in list tightly. Ship a small seed list, and in headless mode learn the real
  one from the `system/init` event: `slash_commands` minus `skills` are the built-ins usable headless, and
  `terminal_slash_commands` are the TUI-only ones. An unknown `/x` in headless mode goes to the fallback.

## Discovery (day one, no process)

Pure file reading, re-run on FSEvents in these folders:

| Source | Location | Scope |
|---|---|---|
| Custom commands | `~/.claude/commands/**/*.md` | user |
| Custom commands | `<repo>/.claude/commands/**/*.md` for each repo in the active Workspace | project |
| Skills | `~/.claude/skills/<name>/SKILL.md` | user |
| Skills | `<repo>/.claude/skills/<name>/SKILL.md` | project |
| Plugins | `installPath` of each entry in `~/.claude/plugins/installed_plugins.json` → `commands/`, `skills/` | per entry `scope` |

Front matter is parsed leniently: `name`, `description`, `argument-hint`, `user-invocable`,
`disable-model-invocation`. A command without front matter takes its first body line as the description.
Skills with `user-invocable: false` are hidden from the Picker. Only the `installPath` named in
`installed_plugins.json` is read, never other cached versions. Name conflicts: project beats user; both
appear with their scope label if they differ in source.

## The Picker

One component, anchored to the composer, with a pluggable `PickerDataSource` (items, ranking, actions).
Used for commands, prompt history (M2), Workspace switching, and breadcrumb segments (M2).

### `/` in the composer

- `/` opens the Picker **only at the start of a message**. The filter text is typed in the field itself
  (there's no separate search field).
- Close the Picker and keep the literal text when: nothing matches, the user types a second `/`, or the
  user types a space without choosing. Users paste paths like `/Users/…`.
- Layered keys: with the Picker open, Esc closes it and Enter accepts. Otherwise Esc interrupts the Session
  and Enter sends.
- Ranking: recently used first, then fuzzy match. Rows show the source (skill/command/plugin) and the scope
  (project/user).

## The Chip

- Accepting a command turns it into a Chip at the leading edge of the field: **a separate view to the left
  of the text view**, not an `NSTextAttachment`.
- An empty field shows the command's `argumentHint` as its placeholder.
- Backspace in an empty field turns the Chip back into plain `/name` text.
- On send, it serializes to `/name args`.
- Restoring a prompt from history re-creates the Chip if its leading `/name` is in the registry.
- Motion: the typed `/rev` morphs into the Chip, and the Picker grows from the composer (the theme spring).

## Prompt history (M2)

Ctrl+R opens the Picker over FTS5 (`prompt_fts`) across all Sessions, filterable by project. Tab inserts
into the composer; Enter jumps to that Session. Rows show the project, the Session name and the date.
