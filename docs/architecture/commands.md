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
    case operation(AgentOperation)  // compact, review: the Runner knows how its harness is asked
    case terminalFallback    // open the session in the terminal and run it there
}
```

Every command is a `CommandEntry` with: `name` (no slash; plugin commands are `plugin:name`), `summary`,
`argumentHint`, `source` (builtIn, custom, skill, plugin, app, mod), `scope` (user/project), and `handler`.

- **Each harness has its own commands**: `HarnessDriver.commands(of:)` is the registry of a Session, and `readCommands` reads the ones in files.
  Picker, Chip and routing are the same for all; a new Session's list follows the agent picked for it. The rest of this page is Claude Code's, and "Codex" below.
- `.prompt` holds the message's first word (`CommandEntry.invocation`): `/name`, or as the harness spells it.
- Skills and custom commands run as `.prompt("/name args")`: the CLI expands them itself, in the TUI and in
  `-p` (verified, see [cli-facts](cli-facts.md)).
- **Built-ins in `slash_commands` run headless (`.prompt("/name")`); every other built-in is
  `terminalFallback`** (roadmap step 20, ADR 0027). Without a learned init event (no headless turn yet), all
  seed built-ins are `terminalFallback`. A fallback runs only when the Session is idle: the Session
  switches to the terminal Strategy (between turns, visibly), and the command is passed to the TUI as its
  **positional prompt** (`claude --resume <id> "/doctor"`), so it can't land in the folder-trust dialog. If
  the TUI is already running and idle, the command is typed into it instead. Port built-ins to native
  handlers one at a time (the porting list is in [requirements](../product/requirements.md)).
- Native so far: `/model`, `/plan`, `/btw` (intents), `/context`, `/usage` and **`/mcp`** (native views). `/mcp`
  opens the MCP Servers sheet (ADR 0130); its changes run `claude mcp …`, never a write of the app's own.
- `BuiltInCommands.entries(learned:fileBased:)` builds the layer; the learned lists are kept in the app's
  defaults (`builtInsLearned`, with the CLI version) so the Picker is right before any process runs.
- Don't hard-code the built-in list tightly. Ship a small seed list, and in headless mode learn the real
  one from the `system/init` event: `slash_commands` minus `skills` are the built-ins usable headless, and
  `terminal_slash_commands` are the TUI-only ones. An unknown `/x` in headless mode goes to the fallback.

## Discovery (day one, no process)

Pure file reading (`CommandDiscovery.discover(DiscoveryRoots)`), re-run by `CommandDiscoveryWatcher` on
FSEvents in these folders. The roots (`claudeHome`, the Workspace's `repos`) are injected; `claudeHome` is the
Workspace's Account's folder (ADR 0109), `~/.claude` for the Default Account; an inherited `CLAUDE_CONFIG_DIR`
is ignored. Files are opened read-only, at most 64 KB each.

| Source | Location | Scope | Invoked as |
|---|---|---|---|
| Custom commands | `~/.claude/commands/**/*.md` | user | `name`; subfolders become namespaces: `git/ship.md` → `git:ship` |
| Custom commands | `<repo>/.claude/commands/**/*.md` for each repo in the active Workspace | project | same |
| Skills | `~/.claude/skills/<name>/SKILL.md` (one level only; the folder name is the name) | user | `<name>` |
| Skills | `<repo>/.claude/skills/<name>/SKILL.md` | project | `<name>` |
| Synced skills | `~/.claude/skills/synced/<bucket>/<name>/SKILL.md`, deduped across buckets | user | `anthropic-skills:<name>` |
| Plugins | `installPath` of each entry in `~/.claude/plugins/installed_plugins.json` → `commands/`, `skills/` | per entry `scope`; entries with a `projectPath` outside the Workspace are skipped | `<plugin>:<name>`, `<plugin>` from `.claude-plugin/plugin.json`, else the key before `@` |
| Synced plugins | `~/.claude/plugins/synced/<bucket>/<plugin>/` (layout assumed, see cli-facts) | user | `<plugin>:<name>` |

Front matter is parsed leniently (`FrontMatter`): top-level `key: value` pairs, quoted strings, `>` and `|`
block scalars; nested maps and lists are skipped; anything else is ignored, never an error. Fields used:
`description`, `argument-hint`, `user-invocable`, `disable-model-invocation` (`name` is not used for the
command name, as in the CLI). Without a `description` the first non-empty body line is the summary.
Skills with `user-invocable: false` stay in the registry with `userInvocable == false` and are left out of
`CommandRegistry.pickerEntries`. Only the `installPath` named in `installed_plugins.json` is read, never
other cached versions. Discovered entries get the handler `.prompt("/name")`; the Chip appends the args.

The watcher watches each folder itself, existing or not (FSEvents reports one created later; `WatchRoot` adds a folder
above it being renamed, such as `.claude` moved away), so nothing outside them reaches it (transcripts,
`.claude/worktrees`, `settings*.json`, `plugins/data`, a build in a repo without `.claude`; ADR 0173), and hands the
fresh result to a callback after FSEvents' coalescing window. `stop()` runs on the callbacks' queue: a `WatchRoot`
callback can still be running when the watcher is replaced. The stream keeps what its callback needs (`Callback`), so a watcher let go of
during one is safe.

### Codex

- **Skills**, read from the folders Codex looks in (`CodexSkillRoots`; codex-facts), so `/` starts no process. While a Session runs, its Codex's own list
  replaces them for that Session (`CodexDriver.readSkills`, again on `skills/changed`): it knows plugins' skills and leaves out what's turned off.
- A skill is sent as `$name args`, with its file, so that of two with the same name Codex takes the one in the Picker. The transcript shows `$name args`.
- **`/plan [text]`** as with Claude, from the next turn on; with text while a turn runs, the text waits for it to end. ⇧⇥ and the mode menu have Plan too. Accept goes back
  to the mode before, as with Claude (ADR 0072; runners.md, "Plan mode in Codex").
- **Built-ins** (`CodexCommands`): `/model`, `/btw`, `/goal` and `/mcp` as with Claude; `/compact` and `/review [what]`, which are operations
  (`ChatRunner.perform`). `/review` alone reviews the uncommitted changes, `/review against <branch>` what changed since
  it left that branch, `/review commit <sha>` one commit (`ReviewTarget`). Any ref will do, but git has to know it (`GitRepo.hasCommit`); else the words are what to
  review, so "commit messages" and "against CLAUDE.md" mean what they say. Codex would stop a running turn for them, so during one they're refused and go back to
  the composer.
- An unknown `/word` is a message, as there is no terminal to run it in. `$` opens no Picker.

### Name conflicts (`CommandResolution`)

The registry holds entries in layers (`.discovered`, `.builtIns`, `.registered`, later mods), each replaced
as a whole, and resolves them together:

- Custom commands, skills and plugin entries share **one namespace**, as in the CLI: per name, project beats
  user, then skill beats custom command (verified) beats plugin (a guess; only `x:y` subfolder commands can
  collide with plugin `x`). Among exact ties (two repos, two synced buckets) the first found wins.
- Entries from other sources (built-in, app, mod) are kept beside them: both appear, labeled by source.
  `entry(named:)` prefers the file-based one.

## The Picker

One component, anchored to the composer, with a pluggable `PickerDataSource` (items, ranking, actions).
Used for commands and prompt history (M2). Workspace switching moved to the Workspace menu (ADR 0090).

### `/` in the composer

- `/` opens the Picker **only at the start of a message**. The filter text is typed in the field itself
  (there's no separate search field).
- Close the Picker and keep the literal text when: nothing matches, the user types a second `/`, or the
  user types a space without choosing. Users paste paths like `/Users/…`.
- Layered keys (`ComposerInput.handle`): with the Picker open, Esc closes it and Enter accepts. With a jump-bar popover open
  (Workspace, Section or Session switcher), Esc closes it (`WorkspaceStore.closeSwitcher`). Otherwise Esc interrupts
  the Session and Enter sends. Popover Pickers take the keyboard when they open (`TakesKeyboard`): a popover
  opened by a click doesn't, and its keys went to the composer behind it.
- Ranking: recently used first, then fuzzy match. Rows show the source (skill/command/plugin, built-in,
  "built-in · terminal" for fallbacks) and the scope (project/user).
- M1 implementation: `SlashCommandRules` (open/close rules), `PickerListView` over the composer, keys from
  the `NSTextView` (`ComposerKey`). A typed `/name args` without a Chip is routed the same way when `name`
  is in the registry; an unknown `/word` (no further `/`) goes to the terminal fallback.

## The Chip

- Accepting a command turns it into a Chip at the leading edge of the field: **a separate view to the left
  of the text view**, not an `NSTextAttachment`.
- An empty field shows the command's `argumentHint` as its placeholder.
- Backspace in an empty field turns the Chip back into plain `/name` text.
- On send, it serializes to `/name args`.
- Restoring a prompt from history re-creates the Chip if its leading `/name` is in the registry.
- Motion: the typed `/rev` morphs into the Chip, and the Picker grows from the composer (the theme spring).

## Shell mode (`!`, ADR 0068)

`!` at the start of the composer turns it into shell mode (a `!` chip; Backspace on empty leaves it; the
slash Picker is off). Return runs the text as a [Shell command](../product/glossary.md#shell-command):
`ShellCommandRunner.start` (Runners) spawns `$SHELL -c` with the shell's `PATH` (`$SHELL -l -c` if it couldn't be read; ADR 0171)
through the supervisor; `ShellCommandStore.run`
keeps a `ShellCommand` per Session and streams into it. Finished commands are attached pills
(`ShellAttachments`); `sendTyped` puts them in front of the prompt with `ShellBlocks.prompt` (slash
commands never carry them). Programs that need a TTY are turned away (`ShellCommandRunner.needsTerminal`).

Shell mode also has: ↑/↓ through `ShellCommandStore.history`; re-run (`rerun`); timing on `ShellCommand`;
"Ask Claude" (`askAboutShell`); the directory a command ends in (`ShellCommandRunner.tracking` writes it to
a temp file) becomes the Session's in the store while it stays inside the Session's folder
(`workingFolder(of:in:)`); a command of 10 s or more ending in the background plays the "finished" sound.

## Prompt history (M2)

Ctrl+R opens the Picker over FTS5 (`prompt_fts`) across all Sessions, filterable by project. Return inserts
into the composer and ⇥ switches scope (ADRs 0093, 0101).

## Prompt history (M2 step 28)

Code: `SessionIndexStore.recentPrompts` / `searchPrompts(_:cwdPrefix:)`, `AppModel.historySearch`,
`HistoryPanel` (AppUI).

- ⌃R in the composer opens the Picker over prompt history. An empty query lists recent prompts (repeats
  collapsed); typing searches with FTS5 (every word as a prefix).
- The search runs off the main thread, like Session search's (`LatestQuery`, [workspaces](workspaces.md)): the last rows
  stay until the new ones are in, and Return, ↑ and ↓ wait for them.
- Scope: the selected Session's project (its Section repo, else its cwd, subfolders included) or all
  projects.
- Prompts from Automated runs are left out: runs repeat the user's prompts many times over (ADR 0038).
- Return puts the prompt back in the composer (ADRs 0093, 0101); ⇥ switches between this folder and all
  folders (`TabKeyMonitor`: the search field would take Tab for focus) (a chrome button beside the search field shows the scope). A leading
  `/name` that's a known command becomes its Chip again, with the rest as its arguments
  (`SlashCommandRules.split`, the reverse of `serialize`). Esc closes. However it closes, the cursor goes
  back to the composer (`ComposerInput.closeHistory`): the panel's search field had the keyboard.

## Native built-ins (M2 step 32)

`BuiltInCommands.native` fixes these handlers whatever the init event says:

- `/model` → intent: with an argument it switches directly; without one the Picker lists the CLI's model
  names. A running headless process switches with the `set_model` control request; the choice is kept
  per Session and passed as `--model` on later starts. The pill under the field names the model with its
  version, as the Account's model list resolves the choice (`initialize`, read at each headless start), never
  "Default" (ADR 0175).
- `/context` → native view: `get_context_usage` over the control channel, drawn as a stacked bar and a
  table (`ContextReportView`). It starts the Session's process if none is running (the user asked).
- `/usage` → native view: `/usage` is sent headless and the CLI's synthetic reply (no API call) is shown in
  `UsageReportView`. The exchange is also in the transcript, as the CLI writes it.
- `/compact` → sent headless as a prompt (it's in the init event's `slash_commands`).
- `/btw [question]` → intent `.sideChat` (ADR 0074): asks in a new side chat (a fork shown in the Side chat
  panel); without a question it opens the panel on a new one. The side chat starts with its Session's model (as forks do, ADR 0175) and
  permission mode (`--permission-mode`; Plan becomes the mode before it), as the desktop app's do. Not the TUI's `/btw` (a side question without
  tools, cli-facts), which headless only offers as a control request.
- `/plan [text]` → intent `.planMode` (ADR 0072). Headless has no `/plan`, so the app toggles the mode:
  `set_permission_mode` (`plan`, or back to the mode it had) on a running process, else `--permission-mode
  plan` at the next start (`HarnessPlanMode`; ADR 0232). With text it enters plan mode and sends the text.
  The mode menu under the field follows the mode the CLI reports (`SessionRuntime.permissionMode`).
- The mode menu under the field (ADR 0103) sets any permission mode the same way (`AppModel.setMode`:
  `set_permission_mode`, else `--permission-mode` from `ClaudeDriver.modeWanted`); ⇧⇥ in the field cycles, without
  Bypass (ADR 0156). Effort:
  `apply_flag_settings` on a running process, else `--effort` (kept per Session like the model).
