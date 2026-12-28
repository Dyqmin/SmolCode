---
number: 0171
title: Children get the PATH of the user's shell, read once from a login interactive shell
status: accepted
date: 2026-12-16
decided-by: Claude, accepted by @Dyqmin
affects: [docs/architecture/cli-facts.md, docs/architecture/commands.md, docs/architecture/process-lifecycle.md, docs/architecture/runners.md]
---
## Decision

When the app was opened from Finder or the Dock (its `PATH` is launchd's bare `/usr/bin:/bin:/usr/sbin:/sbin`),
every process it starts (`claude` headless and in the terminal, the MCP helper and `claude mcp …`,
`claude auth status`, `/usage`, file rewind, and `!` commands) gets the `PATH` the user's Terminal has, read once
from their shell. Only `PATH`: every other variable is still the app's own.

- **Reading it:** `$SHELL -l -i -c "/usr/bin/printf '%s' BEGIN; /usr/bin/printenv PATH; /usr/bin/printf '%s' END"`,
  with two random markers (`printenv` gives the exported, colon-separated form even where the shell keeps
  `PATH` as a list, as fish does; programs by path, so no shell's builtins are used), run through
  the supervisor (Marker, Ledger, own process group), stdin `/dev/null`, from the home folder. Only the text
  between the markers is taken, so banners and nvm or direnv notices don't matter. stderr is read away. Once
  the end marker is in, or after **10 s**, the whole group is killed, so a prompt (oh-my-zsh's update question)
  or a background job started by `.zshrc` can't hang or leak.
- **When:** on first use, by `RunnerServices.ready()`, which every spawn site awaits; callers that ask while it's
  being read wait for the same read. Viewing still spawns nothing (principle 1). On a typical `.zshrc` (nvm,
  fnm, Homebrew) it takes about 1.2 s, once per launch. A prompt sent meanwhile shows at once
  (`AppModel.startingPrompts`), so the wait is behind the message, not between Return and the message.
- **Started from a shell** (any other `PATH`: Terminal, `open` in a shell, tests): nothing is read, the app's
  `PATH` is used as it is, overrides included.
- **Failure** (no shell, timeout, no markers, empty): the app's `PATH`, as before; the debug view says why
  ("Environment" under App).
- **`claude` itself** is looked for on that `PATH` too (installed by nvm, fnm, mise or Volta), then in the known
  locations as before. Log In… waits for it as well.
- **`!` commands** run `$SHELL -c` whenever `PATH` is the user's (read from the shell, or the app was started
  from one): a login shell would run macOS's `path_helper` (`/etc/zprofile`) again, which moves `/usr/bin`
  ahead of nvm and Homebrew. Only with launchd's bare `PATH` (reading failed) they keep `-l -c`, for
  `.zprofile`. tcsh, which doesn't take `-l` with other options, always ends there.
- **Not covered:** other variables a `.zshrc` exports (`JAVA_HOME`, `GOPATH`, `AWS_PROFILE`, `HTTP_PROXY`) don't
  reach children; per-folder hooks (`.nvmrc` with `nvm use` on `cd`, direnv) don't run; a change to `.zshrc`
  takes effect at the next launch. Widen to the whole environment if a real case needs it.

**The last good `PATH` is kept between launches** (added 2026-12-28). The first start of each launch waited for the
shell (0.13–0.5 s measured on one Mac, more with a slow `.zshrc`) to learn a value that rarely changes.

- **Stored:** in the app's support folder (`shell-path.json`, `ShellPATHFile`): the shell, its `PATH`, and which of
  its folders existed. No other variable.
- **Used** at once by the first start of the next launch. The shell is read 5 s later, in the background, for later starts and
  launches. Viewing still spawns nothing: only a start leads to that read.
- **Not used** when `$SHELL` is another one, or a folder that existed is gone (nvm's, after a Node upgrade). When the
  CLI of the harness asked for (`claude` or `codex`) isn't found on it, the shell is read first: `RunnerServices.ready(for:)`, which
  whatever runs a CLI awaits (starts, the terminal, login, usage, connectors, file rewind).
- **A shell that can't be read** leaves the saved one in place, in the file and for children.
- **What it costs:** after a change to `.zshrc`, the first start of the next launch still gets the old `PATH`, and a
  Session started before the background read keeps it until the app quits. Sessions started later get the new one.
- The debug view's "Environment" says which one children get.

## Why

launchd gives a GUI app a bare `PATH`, and the CLI's Bash tool uses the `PATH` of the `claude` process: it
doesn't load `.zshrc` (cli-facts, "Bash tool environment"). So `node`, `npx`, `npm` and everything nvm or
Homebrew installs were "command not found" (exit 127) in Sessions run from the app, while the same commands
worked in the user's Terminal. Agents noticed and put `source ~/.nvm/nvm.sh; nvm use 24` in front of their
commands, forgot it now and then, and failed in commit hooks that need Node. Known folders alone can't fix it:
nvm, fnm, mise, asdf and pyenv put versioned folders on `PATH` (`~/.nvm/versions/node/v24.22.1/bin`), so the
shell has to be asked once.

`PATH` only, because the whole environment brings side effects for little gain: an `ANTHROPIC_API_KEY` exported
in `.zshrc` would silently override every Account's login (ADR 0109), and merging needs rules for what the app
keeps and what the shell's position variables (`PWD`, `SHLVL`, `_`) mean.

## Alternatives

- **The whole environment (`env -0` between markers, merged under the app's):** tried in the same session; it
  covers `JAVA_HOME` and the like, but brings the credential problem above and merge rules. Dropped for now.
- **Run every child through `$SHELL -l -i -c claude …`:** the startup files' cost (1–3 s) on every spawn, their
  output mixed into stdout that the headless Runner parses, and prompts that would hang a turn.
- **A PATH setting in the app:** the user would have to copy their PATH by hand and keep it in step; nvm's
  path changes with every Node version.
- **`-l` only (`.zprofile`):** misses nvm, fnm and most tools, which set up in `.zshrc`.
