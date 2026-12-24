# Review notes (Milestones 1 and 2)

**Top decisions for you** (details in the sections below):
1. Unverified: terminal built-ins passed as the TUI's positional prompt (steps 19–20, item 2).

Decided 2026-11-27 (second round): ADRs 0033 and 0034 accepted (grammar pins kept until upstream fixes land); a slight spring overshoot
([ADR 0044](../decisions/0044-spring-slight-overshoot.md)); the undocumented `claude -p` features accepted
([ADR 0045](../decisions/0045-undocumented-cli-features-accepted.md)); failing steps stay in their group with a
debug split ([ADR 0043](../decisions/0043-failing-steps-stay-in-their-group.md)).

Decided 2026-11-27: ADR 0030 accepted; the audit's SIP blind spot accepted (process-lifecycle.md);
the cold first launch exempted ([ADR 0032](../decisions/0032-cold-first-launch-memory-exception.md));
"Always Allow" kept (runners.md); single-instance guard built
([ADR 0031](../decisions/0031-single-app-instance.md)).

Things built differently from the [requirements](requirements.md), the [roadmap](roadmap.md) or an ADR,
plus open questions, collected while M1 is built without per-step check-ins. Review them together; each one
that's accepted turns into a doc update or an ADR, then gets removed from this list.

## Step 1: ReadModel reader

1. **`TranscriptEntry.unsupported` holds an offset, not the raw text.** Keeping the raw text would hold
   2 MB lines in memory. The debug view reads the bytes on demand (`rawLine(at:)`). This matches the
   `unsupported_entry(sessionId, offset, type)` table. [read-model](../architecture/read-model.md) is updated.
2. **`TranscriptReading` is synchronous** (the scaffold had `async throws`). File reads block anyway, and
   the callers (index, transcript view model) choose their own background executor.
3. **The metadata level skips every `attachment` line**, not "most". Nothing the index needs lives only in
   attachments. If one turns out to be needed, it gets sniffed by `attachment.type` instead.
4. **`JSONValue` lives in AppCore.** It's used for tool inputs (ReadModel) and the control channel
   (Runners).
5. **Branch:** resolved. `m1` was merged into `main` and deleted earlier; everything is on `main`.

## Step 2: SessionIndex

1. **Cold indexing is two passes** (quick head + tail, then a full metadata pass on idle) instead of the
   head + tail read alone. The full pass is needed for FTS5 anyway and took 3.3 s on the real corpus, so
   every Session ends up fully indexed shortly after the first launch.
2. **Extra `session` columns** beyond the sketch: `lastPrompt`, `entrypointsSeen` (per-Session billing
   label), `lastCacheWriteAt` (Cache ring), `relocated`. `prompt` also stores `cwd` (for M2's "filter by
   project").
3. **Rows are keyed by session ID, not path**, and paths are symlink-resolved (`/var` vs `/private/var`).

## Step 3: Layouts and the app shell

1. **The user Layout is one file, `Layouts/layout.json`**, not "any `*.json`" in the folder. Several files
   would need a rule for which one wins; one fixed name avoids guessing.
2. **The theme isn't user-overridable yet.** Tokens (spring, spacing, semantic colors) live in code.
   A `theme.json` next to the Layout is a small follow-up if you want it in M1.
3. **Three small FSEvents wrappers exist** (SessionIndex `ProjectsWatcher`, Layouts `FolderWatcher`, and
   CommandSystem's watcher). Modules can't share one without a new shared module or putting behavior into
   AppCore (which is "no behavior"). Proposal: allow one `FileEvents` helper in AppCore.
4. **Memory over the launch cap:** a warm launch with 1,248 Sessions in one flat SwiftUI `List` settles at
   44–46 MB (Release) vs the 40 MB cap. The live heap is ~19 MB, mostly SwiftUI per-row state, plus ~14 MB of
   malloc fragmentation from launch work. Step 4 (Sections) and the step 22 memory tests revisit it. If it
   stays over, the options are an `NSOutlineView` sidebar or lazily loading Sections.
5. **Cold index in a Debug build takes ~8 s** and peaks at ~99 MB while it runs (it doesn't block the UI).
   Index writes are now batched (one transaction per 64 files or 64 MB), so the sidebar doesn't refetch per
   file.

## Step 18: command discovery (built early, it has no UI dependency)

1. **One namespace for custom commands, skills and plugins** (verified with `-p` probes): one entry wins
   per name: project before user, then skill, then command, then plugin. "Plugin last" is a guess.
   [commands](../architecture/commands.md) is updated; built-in, app and mod entries still appear alongside.
2. **Verified and recorded in cli-facts:** `commands/git/ship.md` → `/git:ship`; skill names come from the
   folder, not front matter `name`; synced skills are listed as `anthropic-skills:<name>` (⚠️).
3. **Guesses to confirm:** the synced plugins layout (`plugins/synced/<bucket>/<plugin>/`; this machine
   only has `.marketplaces.json` there); user vs project with the same name (project wins; verifying needs
   a probe that writes under `~/.claude`, so it wasn't run).
4. **Design choices:** a plugin installed for a `projectPath` outside the Workspace's repos is skipped; a
   plugin `scope` other than `user` counts as project; with two repos defining the same name, the first
   repo wins; `entry(named:)` prefers a file-based entry over a built-in (which one the CLI runs is
   unverified; it matters for step 20).
5. **Probe side effect:** the `--no-session-persistence` probes left one empty project folder under
   `~/.claude/projects` (as cli-facts says they do). It was removed with `claude purge` (dry run first).

## Steps 8–9: Processes (built early, no UI dependency)

1. Resolved: the audit's blind spot for SIP-protected binaries is accepted (process-lifecycle.md).
2. **The Ledger is `ledger.json`** (atomic writes), not `ledger.sqlite`. No ADR covered the format.
3. **A leaked process is killed by pid**, with its start time re-checked before each signal, not by
   process group: a leak's group may contain unmarked processes.
4. **New policy: when a group leader exits on its own, anything left in its group, and marked processes of
   that Session outside it, are shut down.** It follows "no process outlives its purpose"; please confirm.
5. **`reapOnLaunch()` doesn't run the audit itself.** The app calls `reapOnLaunch()` and then `audit()`.
   `audit(scope:)` takes a filter so parallel tests can't kill each other's processes.
6. Process listing uses `KERN_PROC_UID`, and start-time matching uses a 1 ms tolerance (`Date` through JSON).

## Step 4: Workspaces

1. **The Workspace switcher Picker is anchored to the toolbar**, not the composer (the glossary says the
   Picker is "anchored to the composer"). The switcher has nothing to do with the composer; it's the same
   Picker component.
2. **Shortcut ⇧⌘O** for the switcher. No shortcut was specified.
3. **Unsorted shows at most the 300 most recent Sessions** when expanded (1,248 on this machine). Older ones
   stay searchable once search exists (M2 prompt history); a "show all" is easy if you want it.
4. **Manual moves in M1 use a context menu** ("Move to" a Section of the current Workspace, "Sort
   Automatically"). Drag and drop stays M2.
5. **Memory:** with Sections and a collapsed Unsorted group, a warm Release launch is at 40 MB, exactly the
   cap. Step 22 makes it a test.
6. **The window title shows "SmolCode"**, the Xcode target's product name, not `AppIdentity.name`. Renaming
   the product is part of choosing the final name.

## Step 5: Transcript

1. **Not done in step 5:** tool results offloaded to `tool-results/*.txt` (shown as whatever the JSONL holds),
   and subagent transcripts on expand. Both need a fixture check of how the JSONL points at them.
2. **Row heights are measured, not automatic.** `usesAutomaticRowHeights` with `NSHostingView` gave wrong
   heights for wrapped text (rows overlapped). Rows not yet decoded use a 44 pt estimate, so the scroller can
   adjust slightly while scrolling up through an unseen part.
3. **Tool result text is capped** at 20,000 characters and 40 lines per step in the row.
4. **Thinking blocks** show as a collapsed "Thinking" disclosure when they have text (most are empty in the
   corpus).
5. **A debug launch argument `-openSession <id>`** opens a Session at launch. It's used for screenshots and
   memory checks; harmless in production.
6. The memory finding (autorelease pools in the scanner) also lowered the cold-index peak; step 22 measures it.

## Steps 10 and 14: HeadlessRunner, lock, idle timeout, concurrency (built early, no UI)

1. **`claude -p` open points (unverified, to check in step 13 with real runs):**
   - `control_request` subtypes other than `can_use_tool` are decoded as `.other` and not answered. If the
     CLI waits for a reply to one of them, a turn could stall.
   - The wire format for "this session" / "always" approvals (`updatedPermissions`) isn't verified, so
     `PermissionDecision` doesn't send them yet.
   - ExitPlanMode is answered with `updatedInput: {plan}` as in the fixture; whether the CLI also wants
     `planFilePath` is unverified.
   - Queued prompts and the interrupt's `still_queued` aren't modelled; `running` ends at `result`.
2. **No PreToolUse-hook fallback** if `--permission-prompt-tool` disappears: the Runner reports
   `permissionPromptToolRejected` and stops (CLAUDE.md: never work around a `-p` problem silently).
   runners.md is updated. New verified facts in cli-facts: an unknown flag → `error: unknown option` on
   stderr, exit 1; `procStart` in the sessions registry is UTC, whole seconds.
3. **`SessionRunner` changed shape:** `start(_ launch: SessionLaunch, cwd:)`, async `interrupt`/`shutdown`,
   plus `currentState`, `lastActivity`, `sessionID`. The hidden-flag failure arrives asynchronously
   (`failure` + `exited`), not as an error from `start`.
4. **A small race in `ProcessSupervisor`:** `stop` during the cleanup after a process exited on its own
   returns before the Ledger row is removed. Not fixed yet (Processes); harmless but noted.
5. **Registry matching:** an entry without `procStart` matches when `startedAt` is within −1…+120 s of the
   process start; with neither, a live pid counts as the owner (errs toward view-only).
6. `events` and `state` streams have one consumer each; AppUI will wrap them in an `@Observable` model.

## Step 6: Catch-up card

1. **A Session never opened in the app has `lastSeenOffset = 0`**, so its first card summarizes the whole
   Session. That's deterministic and often useful, but for old Sessions it can be long (it's capped at 5
   files and 5 commands, with "and N more").
2. **"Done" on the card marks the card's range as seen.** Scrolling to the bottom in the key window also
   advances `lastSeenOffset` (read-model.md), but the card stays until dismissed or the Session changes.
3. Failing commands are listed first; "Claude asks" replaces "Last message" when the last text ends with `?`.

## Step 7: Live tail and "working"

1. **New CLI fact (interactive TUI, 2.1.332):** a message's `text` and `tool_use` lines reach the JSONL only
   together with the tool's result, seconds after their timestamps. A terminal Session's live tail shows
   the prose after the tool finishes. Recorded in cli-facts (⚠️, observed once). Not a `-p` issue.
2. **"Working" uses two signals:** registry `status: busy`, or a transcript write in the last 10 s. The
   10 s window is a guess; step 15 turns this into the four Attention states.
3. **Bug found and fixed while verifying:** file events that arrived during a refresh were dropped; they now
   queue one more refresh (test added).

## Steps 11–13: in-flight rows, composer, approvals

1. **Verified with a real run:** a new Session sent a prompt through the app's own code path (the opt-in
   `HeadlessEndToEndTests`, Haiku, 4 s). The reply landed in the JSONL, the in-flight row was replaced, and no
   process was left. The test Session was purged.
2. **Verified with a probe:** "Allow for this session" = `updatedPermissions` with the CLI's suggestion
   (`setMode acceptEdits`, destination `session`); the next Write wasn't asked. Recorded in cli-facts.
3. **In-flight rows are matched by `message.id`, not `uuid`.** Stream deltas carry `api_message_id` (=
   `message.id`) but no per-line uuid until each block finishes; matching the message is what avoids double
   rendering. Prompts are matched by "a new prompt row appeared".
4. Resolved: "Always Allow" is kept; the CLI writes the settings file, the app doesn't (runners.md).
5. **Approval cards don't show "which files it touches" beyond the tool input's path**; there's no diff yet
   (M2 diff view).
6. Resolved: quitting now stops running `claude` processes first (process-lifecycle.md, "Shutdown").
7. **Footprint with the 34 MB transcript open is now 60 MB** (was 40; cap 80): the launch-time audit reads
   every process's arguments. Step 22 measures it properly.
8. Streaming text renders as plain text and becomes Markdown when the JSONL row replaces it.

## Step 16: terminal Strategy (forkpty, EmbeddedTerminalRunner, needs-you hooks)

1. Resolved: ADR 0030 (`UserPromptSubmit`) accepted; README Part 3 lists five hooks.
2. **Unverified TUI hook assumptions (❔ in cli-facts; no interactive `claude` was run):** `PostToolUse`
   after an approved tool; what fires on a denial; whether a late `Notification` still fires after a quick
   answer; whether a user's `disableAllHooks` / managed-hooks-only policy also drops `--settings` hooks (then
   terminal Sessions get no "needs you"); how the TUI reacts to SIGINT on its group (`interrupt()`).
3. **The hook forwarder is `/bin/sh -c '… | /usr/bin/nc -U -w 2 <sock>'`** to
   `~/Library/Application Support/SmolCode/hooks.sock` (0600). Attribution uses the Marker, not the payload's
   `session_id` (which `/clear` changes).
4. **Key routing uses a local `NSEvent` monitor** (SwiftTerm's key methods aren't `open`). Option types
   characters (`optionAsMetaKey = false`) so Polish letters work; please confirm.
5. **Scrollback cap 2,000 lines**, silent bell, only http(s) links open.
6. The PTY child execs via `posix_spawn(SETEXEC)` after `forkpty` (keeps the fd and signal rules).
   A second app instance quits at launch (ADR 0031), so the hook socket is never contended.

## Steps 15 and 17: Attention states, Strategy switching

1. **Verified with a real TUI run** (opt-in test, no prompt sent, no API cost): opening a new Session in the
   terminal started the interactive `claude` under the supervisor; "Back to Native" ended it (SIGHUP, exit
   129); no marked process and no project folder were left.
2. **Plain Terminal.app Sessions (not started by the app) can't show "needs you"**: they have no injected
   hooks. They show working (registry/JSONL) and done-not-reviewed (working stopped while the app watched).
3. **Shortcuts chosen:** ⌘T Open in Terminal / Back to Native, ⌘J next needs-you, ⌘N New Session, ⇧⌘O
   Workspace switcher.
4. **Stable ordering** = Attention group, then a position frozen at first sight. A Session changing group
   moves (as principles.md allows); new Sessions appear at the top of their group.
5. **Notification permission** is requested the first time something needs you, not at launch.
6. **The "working" count on the Workspace switcher** isn't there; it shows the "needs you elsewhere" count
   only (what principles.md asks for).
7. A new `sessionHeader` component is in the default Layout (state text in the header, as principles.md
   requires).

## Steps 19 and 20: `/` Picker, Chip, built-ins

1. **Docs disagreed:** commands.md said every built-in starts as `terminalFallback`; the roadmap says the
   init event's `slash_commands` run headless. Built as the roadmap says; commands.md is updated.
2. **⚠️ Unverified:** a terminal fallback passes the command as the TUI's positional prompt
   (`claude --resume <id> "/doctor"`). That the TUI runs a positional *slash command* wasn't probed (it
   needs a trusted folder or an isolated config dir with the first-run flow). If it doesn't, the fallback
   would send `/doctor` as a message. The terminal is visible, so a failure is visible too.
3. **An unknown `/word`** typed without a Chip goes to the terminal fallback (commands.md); `/path/like/this`
   stays a literal prompt.
4. **Morph animations are simple** (scale + fade with the spring) instead of `glassEffectID` morphs between
   the typed `/rev` and the Chip. Worth a polish pass.
5. **Verified by driving the real app** (System Events typing): `/re` opens the Picker above the composer with
   source/scope labels; Return makes a `/recap` Chip with the summary as placeholder.
6. The Chip's argument hint falls back to the command's summary when there's no `argument-hint`.

## Step 21 and app commands

1. **Shortcuts moved into real menus** (File › New Session… ⌘N, Switch Workspace… ⇧⌘O; Session › Next That
   Needs You ⌘J, Open in Terminal / Back to Native ⌘T, Stop Turn ⌘.; View › Show Debug ⌥⌘I). Shortcuts on
   hidden buttons didn't fire, and menus make them discoverable.
2. **Debug is ⌥⌘I, not ⌥⌘D:** ⌥⌘D is the system's "hide the Dock" shortcut.
3. **⌘N replaces "New Window"** from the WindowGroup. It uses the Workspace's repo when there's exactly one,
   otherwise asks for a folder.
4. **Bug fixed:** selecting an unknown Session ID showed an empty "New Session" header and composer.

## Exit criterion 4, checked end to end (2026-11-27)

The opt-in `ApprovalAndResumeEndToEndTests` (Haiku, 7 s) ran through the app's own code path: a new
Session asked to Write a file, the request arrived as an inline approval and was allowed, and the file was
written. After shutdown (as the idle timeout does), the next prompt resumed the **same Session ID** and
recalled the content. No marked process was left. The test Session was purged afterwards. Run them with
`E2E_CWD`, `E2E_APPROVE_CWD`, `E2E_TERMINAL_CWD` set to scratch folders (see the tests for details).

## Step 22: memory tests

Measured as growth over each test's own baseline, against the cap minus the 29 MB app baseline (launch:
11 MB, normal use: 51 MB). Launch and huge-transcript scenarios run in a fresh child `xctest` process.

| Scenario | Growth | Budget | Result |
|---|---|---|---|
| Warm launch, 150 Sessions, 3 Workspaces | +3.0 MB | 11 MB | pass |
| Cold first launch (full index) | +31–34 MB | 11 MB | **expected failure** |
| Cold launch with `MallocLargeCache=0` | +3.9 MB | 11 MB | pass |
| Open a 50 MB transcript, decode 40 rows | +6.5 MB | 51 MB | pass |
| Switch Workspaces 20× | 0.0 MB | 5 MB | pass |
| Open/close 20 transcripts | +0.3 MB | 5 MB | pass |
| 20 spawn/kill cycles | +0.3 MB, no marked processes, Ledger empty | 5 MB | pass |

1. Resolved: the cold first launch is exempt from the launch cap
   ([ADR 0032](../decisions/0032-cold-first-launch-memory-exception.md)); no allocator setting ships.
2. Resolved: a single-instance guard (`InstanceLock`, [ADR 0031](../decisions/0031-single-app-instance.md))
   stops a second copy from reaping or auditing the first copy's processes.
3. Fixed after the report: the on-disk index now has a 5 s SQLite busy timeout (two models on one file
   failed with "database is locked"), and `AppRootView(model:)` lets tests host the real view tree.
4. The step 11–13 note blaming the launch audit for 60 MB isn't confirmed (the audit costs ~1 MB); the malloc
   cache above is the likelier cause.
5. `scripts/make-fixtures --projects DIR [N]` generates a 150-Session tree at test time; MemoryTests take
   ~35 s.

## Design pass (after M1)

Spec: [visual-design](visual-design.md), [ADR 0033](../decisions/0033-visual-design-language.md) (accepted). Screenshots were taken on synthetic Sessions (`scripts/make-fixtures --showcase`,
launched with `-claudeProjectsPath` / `-supportPath`), never on real transcripts.

1. **The Session header row is gone**: its content is the window title, subtitle and a toolbar button. The
   Attention dot isn't in the toolbar (it sat inside the Workspace button's capsule); the subtitle names
   the state.
2. **Layout schema v1 gained `overlay`** without a version bump (older files still decode).
3. **Bug found and fixed:** a refresh with no changes evicted the last row's decoded content, so after a
   width change the table measured it with the 44 pt estimate and clipped it.
4. **Tables in replies were dropped entirely** before; they now render as a grid.
5. The Catch-up card shows one paragraph: the reply's first (its conclusion), or the last one when it ends
   with a question.
6. Not reviewed visually: approval cards (need a live request), the terminal pane, the Workspace editor.

## Milestone 2

1. **Step 23:** the context window isn't in the JSONL. Until a headless turn reports it, a model without a
   `[1m]` suffix is assumed to have 200k (the tooltip says "assumed").
2. **Step 24:** the Cache ring needed the time of the last API response (reads refresh the TTL too), so the
   index got a `lastResponseAt` column (migration `v3-last-response`, backfilled from the last cache write).
3. **Step 25:** the diff view has no line numbers (an Edit records the snippet, not its position) and shows a
   `Write` as the whole new content. Jumping from a diff back into the transcript isn't built yet.
4. **Step 26:** see ADR 0034. A memory check of highlighting moves to step 33 with the other M2 memory tests.
5. **Step 29:** drag and drop uses SwiftUI's `draggable` / `dropDestination` with the Session ID as text. It's
   covered by store tests and checked by eye, but a real drag wasn't automated (no UI test driver).
6. **Step 31 (`claude -p` report):** strict MCP mode drops plugin servers, and plugin definitions can't be
   passed through `--mcp-config` (they rely on `${CLAUDE_PLUGIN_ROOT}`), so choosing specific servers
   always leaves plugin servers out. Headless runs on this machine listed no claude.ai connectors even by
   default. The inline config can contain tokens and is visible to the same user's `ps`.
7. **Step 32 (`claude -p` report):** two undocumented control requests work and are now used: `set_model`
   and `get_context_usage`. Like the hidden `--permission-prompt-tool`, they can change without notice; a
   failure shows as "Couldn't read the context" / "Couldn't switch the model". Headless `/usage` states the
   subscription powers it (billing evidence). `/usage` and `/context` replies are written to the
   transcript by the CLI.
8. **Step 33:** reading 2,000 edits first measured +56 MB. Live heap was only 11.6 MB; most of it was
   the test's own fixture (a 5 MB file built as one string). The fixture is now streamed (+16 MB). The
   change set is also decoded in one sequential pass now (`forEachEntry(at:)`) instead of 2,000
   `entry(at:)` calls, each allocating a 64 KB chunk.

## Message actions, Rewind and Edit (ADR 0059, 2026-11-28)

1. **Probed (`claude -p` report).** `--resume-session-at` *without* `--fork-session` continues the same
   Session (stream-json too) and `--rewind-files` restores files (cli-facts, "Rewind"). Both are hidden flags.
   The app's own buttons haven't been clicked through yet.
2. **`claude -p` report: no file checkpoints headless.** `-p` saves none unless
   `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING` is set (now set by the app). Messages sent headless before this
   change can only rewind the conversation; the dialog says so.
3. Reply groups break only at your prompts and compactions. The desktop app also breaks them at messages
   from other Sessions ("Received message from …"); here those sit inside the group.
4. Pin and Read aloud from the desktop bar aren't ported.
5. The index, prompt search (Ctrl+R) and the Catch-up card still include prompts from rewound branches.
6. The first message can't be rewound or edited; its Fork starts a new Session in the same folder with the
   message as a draft.
7. Hover was checked in an offscreen render (reply bar), not in the running app (that would have meant moving
   the pointer).

8. **Fixed after @Dyqmin's first try (2026-11-28):** "Rewind Conversation and Code" failed with
   `alreadyRunning` (the file rewind spawned before the idle process stopped); the error banner had no way to
   close it (now ×); in-flight rows reconciled only while the transcript was on screen, so a reply that landed
   while the Changes view showed (or deltas that trailed the JSONL line) left stale raw text at the end; tail
   rows weren't re-measured when the table was rebuilt; every reload dropped all measured heights, so an edit
   or rewind made rows jump (heights are now kept per row and line count).

## New Session branch and model (ADR 0060, 2026-11-28)

1. **Branch and model chips** under a new Session's composer, beside the folder chip. Tested with throwaway
   repos (worktree, refused switch, model stored); not clicked through in the app yet.
2. **Worktrees live in the app's support folder** (until ADR 0204, 2026-12-24: now the repo's `.claude/worktrees/`) (`Worktrees/<repo>-<id>`), on a new branch
   `appname/<id prefix>`, not inside the repo like `claude --worktree`. Please confirm the place and the
   branch name.
3. **Switching in place is refused** with tracked changes or while another of our Sessions runs in the repo.
   Sessions run from another terminal or an editor aren't detected.
4. **Not done:** copying untracked local files (`.env`, `settings.local.json`) into them,
   and a model chip for existing Sessions (`/model` covers it).
5. **Worktree list** (ADR 0061): Session ▸ Worktrees… lists the app's worktrees from their folder with their
   Session, changed files and branch-only commits; Remove keeps a branch that has commits of its own.
   Tested with throwaway repos; not clicked through in the app. Removing a worktree leaves its Session in the
   sidebar, but the Session can't be continued (its folder is gone).

## Dictation (ADR 0062, 2026-11-28)

1. **Mic left of Send**, click or hold. Probed on `say` voices (no microphone): Apple Dictation PL 0.35 s,
   EN 0.2 s, one word wrong in each; Parakeet Ultra exact, 1.0–1.5 s in a Debug build. Not tried with a real microphone or a real (accented) voice yet: please compare the three
   engines in Settings ▸ Dictation.
2. **Foundation Models tidies English only**; it translated Polish when tried. Its output is dropped when it
   rephrases (word-keeping check), so English often comes back only rule-cleaned.
3. **New dependency FluidAudio 0.18.3** (`traits: []`). Parakeet Ultra downloads 595 MB on the first click
   and is unloaded after 2 quiet minutes (memory budget exception, about 600 MB while loaded).
4. **Not done:** live text while speaking, a keyboard shortcut (e.g. hold Fn like Wispr Flow), and dictation
   outside the app.

## Remote Control (ADR 0064, 2026-11-28)

1. **Headless Remote Control uses a hidden control request** (`remote_control`), probed on your account
   with your approval: the link came back in 1.1 s and a prompt ran normally. Hidden means it can change
   without notice, like `--permission-prompt-tool stdio`.
2. **Not tried yet:** typing on the phone or claude.ai into a Session, and answering an approval there (the
   app drops the card on `control_cancel_request`, which the CLI sends; unprobed).
3. **A Session with Remote Control on never times out** (pinned), so it can hold one of the 4 process slots
   until turned off.
4. Prompts from the phone run as turns the app didn't start; they show as they land in the transcript, and
   the composer stays usable meanwhile.

## Diff comments and plan mode (ADR 0071, 0072, 2026-11-29)

1. **The diff stays the Session's own edits**, not the git working tree like the desktop app. Line numbers
   come from finding each edit's new text in the file now; an edit whose text was changed later shows no
   numbers. **Future (asked by @Dyqmin, 2026-11-29):** consider a switch in the diff view between this
   Session's edits and the whole git working tree (the desktop app's `main → working tree`).
2. **"Accept and use auto mode" works** (smoke test, 2026-11-29): the next prompt ran in `auto`.
3. **Reject** denies with "The user rejected the plan." and interrupts the turn. What the desktop app sends
   for Reject wasn't in the transcripts (only Revise was).
4. **Smoke-tested in a scratch build (2026-11-29, Haiku, by Accessibility):** diff comments end to end (the
   sent prompt matches the desktop format), `/plan`, the Plan mode chip, the plan card, the Plan view,
   selection → popover → two comments → Revise (Claude revised the plan from both), Accept and use auto
   mode. Fixed on the way: the comment editor didn't take the keyboard (typing went to the composer and
   Return sent it as a prompt), comment cards above the composer were see-through, paths in comments
   weren't relative under `/private/tmp`, the diff view grew to ~870 MB on 8,000 lines (now a table, ADR
   0073). Not tried: the `+` under a real pointer, Reject.
5. **Headless has no `/plan`** (claude -p finding, cli-facts): the app switches modes with the control
   request instead. It works on 2.1.332 without a model call (end-to-end test, opt-in).
6. **Follow-ups seen in the smoke test:** a prompt carrying diff comments shows them as raw text in its
   bubble (the desktop app draws comment cards); the CLI's plan file in `~/.claude/plans` is listed among
   changed files; diff lines are no longer text-selectable (Copy Line instead, ADR 0073); with the
   accessibility tree walked in full, a table hands over every row (VoiceOver itself asks for visible rows).
7. **Memory baseline:** a Debug build with one Session open sat at ~150–160 MB before any diff, above the
   ~80 MB target of ADR 0012 (the diff view adds ~50 MB with 8,300 rows expanded). Not investigated yet.

## Side chats (ADR 0074, 2026-11-29)

1. **Forks, not side questions:** chosen with @Dyqmin after comparing both. The headless `side_question`
   control request (the TUI's `/btw`) works and is recorded in cli-facts, but isn't used.
2. **A side chat uses its Session's model** (the one chosen here, else the one its replies came from), like
   the desktop app's did. Not in the brief; it keeps a Haiku Session's side chats on Haiku.
3. **Smoke test** (scratch build, real transcripts read-only with a scratch index, Haiku): the two desktop
   side chats of a `metin2-ui` Session are hidden from the sidebar and marked under the reply they branched
   after; clicking a marker opens it in the panel without its copied history. `/btw` in a test Session made
   a fork titled "btw: …" that answered from the Session's context; a follow-up and a second side chat from
   the panel's + worked, and their markers stacked. Fixed on the way: a side chat started here showed only
   the streaming text (its file didn't exist when the panel opened it; it now follows its index row like a
   new Session), and the marker cut the question short. Test transcripts purged.
4. **Not done:** "Add to message" (an answer into the composer) and "Continue as fork" from the earlier
   proposal: with side chats as forks, they'd need their own decision. Approvals in a side chat show in the
   panel and make the Session "needs you", but weren't tried. The panel's tabs don't close individually.
5. **Unrelated fix:** `GitRepo.git` waited with `waitUntilExit()` on a background thread, which sometimes never
   returned after git exited; `GitTests` hung for hours (orphaned test processes from earlier runs were still
   there). It now waits for the termination handler. The same call runs in the app (branch chip, worktrees).

## CLI simulator (ADR 0076, 0077, 2026-11-30)

1. **Headless finding, against the brief:** the brief's "facts already learned" (one JSONL line per block as
   it ends; the thinking line seconds before the text line; a block's line before its `content_block_stop`)
   were not reproduced. In all six recordings and in one turn launched exactly like the app (default model,
   no safe mode), 2.1.332 wrote every line of a message together 10–24 ms after `message_stop`, as cli-facts
   already said on 2026-11-27. The recordings, the replayer, runners.md and cli-facts follow what the CLI
   does; the app's logic works with either order.
2. **Real timing found an app jump:** between thinking and text, the in-flight row gave the action bar room
   to the started-but-empty text block, and the reply shrank by 30 pt for one display pass (the old fake hid
   it, since the thinking line had already landed). Fixed in `InFlightRowView`; `thinking` now shows 0 jumps.
3. **Resolved by ADR 0092 (approvals above the composer): Allow removes the approval card at once** (`approval` scenario: one SHRINK of 243 pt): the card
   goes on click, while the tool's row lands ~75 ms later and is much shorter. Options: keep the answered
   card (dimmed, "Allowed") as an ephemeral row until the turn ends, or collapse it into a one-line
   "Allowed Write hello.txt" note under the tool run. Not changed: it's a design choice.
4. **Recordings use `--safe-mode --strict-mcp-config` and Sonnet** (thinking with `--effort high`, the rest
   low/medium), not the app's plain launch, so your CLAUDE.md, MCP servers and hooks stay out of them. Safe mode still lists skills and plugins in `init`, so the profile redacts them (and the
   `session_context` email, org/account IDs, the system prompt snapshot).
5. **Replayer limits:** an approval continues as recorded even when the app denies; an interrupt in a
   recording without one plays the end of `interrupt` with that recording's cut-off text; `approval` and
   `interrupt` stall at their gate until the app answers or presses Esc (as the real CLI would).
6. **Drift ordering is checked by outcome sets** (before / after / tie within 3 ms), compared with the saved
   recording of the same scenario; timing gaps are printed but not compared.
7. **Cost:** 8 real turns in total (6 Sonnet recordings, 1 app-like probe on the default model, 1 Sonnet drift
   run), all on the subscription (`apiKeySource: "none"`), so no money was charged: they count against the plan's
   usage limits. The CLI's `total_cost_usd` (an API-price estimate it reports even on a subscription) summed to
   $0.38; a full re-record is ~$0.17 of that estimate, a drift run ~$0.04.
8. **Recordings are never committed (ADR 0077, your call before open-sourcing):** raw logs always carry
   something new to scrub (API request/message IDs and thinking signatures traceable to the account, usage
   numbers), so `scripts/sim/recordings` is gitignored and the commits that had them were rewritten (nothing had
   been pushed). Committed instead: `scripts/sim/schema/claude-code` (schema + content-free skeletons). The
   recorder still makes IDs synthetic and blanks signatures (profile `anonymize`), and the privacy check
   (`derive-schema`, selftest, `RecordingPrivacyTests`) rejects real-looking IDs in what is committed.
9. **Skeletons replace reply text with filler** of the same length and Markdown shape (letters from a fixed
   lorem stream by position; spaces, digits and Markdown kept), so layout and the delta-to-JSONL swap behave
   like the real turn, but code fences lose their language tag and words read as gibberish. A local recording
   of the same name takes precedence when you have one.

## Design update of 2026-12-02 (ADR 0103)

1. **Bypass needs a flag at launch (headless finding, reported):** `set_permission_mode bypassPermissions` is
   refused (`bypass_not_launched`) unless the process started with `--allow-dangerously-skip-permissions`. The
   app now passes that flag on every spawn (headless and terminal): by itself it bypasses nothing, it only makes
   Bypass choosable. Alternative if you'd rather not: pass it only once Bypass is picked, which restarts the
   process between turns.
2. **Effort uses `apply_flag_settings`** (undocumented control request, session-scoped, writes nothing).
   `update_settings` would persist effort to `~/.claude/settings.json` and is never used.
3. **Five effort levels**, not the design's four: the CLI has `xhigh` between High and Max.
4. **No plan name** in the Plan usage card (the design shows "Max"): nothing the app reads carries it.
5. **"Default mode"** shows when neither a running process nor the JSONL says which mode applies (your
   `defaultMode` setting decides; the app doesn't read settings files). Older Sessions fill in mode and effort
   only when they next change (no index re-read).
6. **Main models are aliases** (Opus, Sonnet, Haiku → the CLI's latest of each), not pinned "5.5" names, so the
   menu doesn't go stale; the pill shows the resolved name from the last reply.
7. **Attach (+)** inserts `@path` mentions from an open panel (relative to the Session's folder); the design
   doesn't say what it does.
8. **Not seen live yet:** mode/effort switching on a running process, Bypass in a real Session, the card's
   branch row and Changes row with real git Sessions, the sidebar's Workspace card above Plan usage, light ink.

## Task list and question card (ADR 0104)

1. **Headless finding, reported:** `claude -p` (2.1.335) gives current models no task tools (`TodoWrite`,
   `TaskCreate`, …), so Sessions the app runs never kept a checklist. The desktop app opts in with a launch
   option; the app now sets `CLAUDE_CODE_ENABLE_TODO_TOOLS=1` on headless spawns. It's undocumented. To drop it,
   remove it from `HeadlessCommand.environment`; desktop Sessions still show their lists either way. Kept, and
   guarded: the recorder sets it like the app and `scripts/check-claude-drift` fails if the task tools go
   missing (2026-12-03).
2. **The desktop's checklist is `mcp__ccd_turn__update_plan`**, which we used to hide. Like the desktop app, one
   list shows, at its latest update, only while the turn runs (ADR 0105).
3. **Seen in a scratch build** (synthetic desktop-style turn): the pills and the newest card. The question card
   was checked only as an offscreen render, not in a live headless turn.
4. Not yet: the Task list in the Catch-up card or the sidebar.

## Running step (ADR 0105)

1. **Second looping animation**, decided by you: the working dots. Coral (`activity` palette color, `#D97757`),
   still under Reduce Motion.
2. **The running line's present tense** ("Switching to master and pulling…") is a rule in the desktop app's
   web code, not a model call; ours follows the same rules (`ActivityPhrase`, ADR 0106). Its finished form
   ("Pulled …") exists too, unused until group titles take it.
3. **Seen in a scratch build**: the dots on a tool call streaming in ("Working"). A step running long enough to
   show its description and timer is covered by a unit test only (the simulator's tools finish instantly).

## Find in Files (ADR 0118, 2026-12-05)

1. **ripgrep isn't bundled**, decided (ADR 0119: SSH later). Without `rg` the dialog asks to install it.
2. **Flat list, not grouped by file** (JetBrains, not Zed). Rows are syntax-coloured since ADR 0119.
3. **Opening goes to the line**, not the exact match (the match isn't selected in the Files panel).
4. **Seen in a scratch build:** typing, streaming results, the preview with marks, Open into the Files panel at
   the line. Not driven there: the ⌥⌘ toggles and the ↑↓/↵/esc keys (no keystrokes into the scratch app); a
   regex error and a missing `rg` are covered by unit tests only.

## MCP status, sign-in and the editor (ADRs 0129, 0130, 2026-12-08)

1. **`claude -p` reports (CLI 2.1.339, cli-facts "MCP status, sign-in and switches headless"):**
   - In a headless Session the model can't sign in to an MCP server ("this session is non-interactive"). The app
     now does it over the control channel with the **hidden** `mcp_authenticate`. It's undocumented and can
     change without notice; failures show on the server's row.
   - **`mcp_toggle` persists**: it writes `disabledMcpServers` into `~/.claude.json` for the folder, so it isn't
     per-Session. The app never sends it. Per-Session switches are deny rules (`--disallowedTools`) instead; a
     switched-off server still connects.
   - `init`'s `mcp_servers` (2.1.332) didn't list claude.ai connectors, but `mcp_status` (2.1.339) does: 27 on
     this machine, most of them `needs-auth`.
   - `--no-session-persistence` still adds a `projects[<cwd>]` entry to `~/.claude.json` for a new folder. The
     helper runs in the Session's own folder, which already has one.
2. **Not verified (probe blocked by the auto-mode check):** that a deny rule still removes a server's tools in
   Bypass mode. To check: switch a server off in a Session, set Bypass, ask Claude to use the server.
3. **The probes changed one thing in your account:** a Linear OAuth client registration (DCR) made by
   `mcp_authenticate` against `https://mcp.linear.app/mcp`. Nothing was signed in. The probe's
   `disabledMcpServers` entry was undone, and the probe folders were purged.
4. **Not seen live yet:** the popover's groups, dots, Check, Sign In (OAuth and claude.ai Done), and the MCP
   Servers sheet's Add / Remove / Sign Out. Covered by unit tests (`MCPStatusTests`) and the app build only.
5. **Design choices to look at:** the claude.ai connectors group can be long (27 rows here; the list scrolls
   after about ten). No mark on the MCP button for servers needing sign-in, since most connectors stay
   `needs-auth` on purpose.
6. **2026-12-09, ADR 0131 (your call):** the popover now lists only usable servers, with readable names and no
   Sign In; servers needing a sign-in or failed are denied at spawn; the sheet has Active / Not active with
   Connect. Not seen live yet.
7. **2026-12-09, ADR 0132:** the ⋯ menu (Refresh Tools List, Disconnect, Remove…), server pages with per-tool
   Needs approval / Always allow / Blocked. **Disconnecting a claude.ai connector can't be done by the CLI**
   (`mcp_clear_auth` refuses them), so it opens claude.ai's connector settings, like the TUI. "Atlassian MCP" is a
   second, never-connected Atlassian connector on your claude.ai account (`/v2/mcp`). To check: Always allow on a
   tool really skips the approval card (needs a model call). Not seen live yet.
8. **2026-12-09, ADR 0133:** Connectors button beside the composer's + (top-bar one removed), titled popover with
   Refresh and "Use for New Sessions in <folder>", a Connectors row in the Session card, the status saved and
   shared across the Account's folders, read at Session start. No check at launch (principle 1). Not seen live.
9. **2026-12-09, ADR 0134 (your call):** the composer button is gone again; the card's Connectors row is the one
   place, holding what the popover had. Not seen live.
10. **2026-12-09, ADR 0135 (your call):** switches are per folder, shared by every Session in it; the folder default
    and "Use for new Sessions" are gone. Earlier per-Session choices aren't read any more (every folder starts all on).

