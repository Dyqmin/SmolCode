# Workspaces

Module: `SessionIndex` (model and assignment), with the sidebar and the Workspace card in `AppUI`. ADRs:
[0019](../decisions/0019-workspace-section-session.md), [0049](../decisions/0049-workspaces-hold-only-chosen-sessions.md),
[0128](../decisions/0128-membership-rules-show-sessions-from-other-apps.md).

## Model

**Workspace › Section › Session.** It lives entirely in our SQLite; Claude Code knows nothing about it.

```
account(id, name, configDir?)                      -- ADR 0109; id 1 = Default Account (configDir NULL)
workspace(id, name, sortOrder, accountId, membership)   -- accountId defaults to 1, no foreign key; membership: rule id
workspace_repo(workspaceId, path)                  -- repo folders, absolute, standardized
section(id, workspaceId, name, kind, repoPath?, sortOrder, defaultFolder?)   -- kind: repo | custom
session_assignment(sessionId, workspaceId, sectionId, manual BOOL)   -- manual is always 1 since v11
session_exclusion(sessionId, workspaceId)          -- removed from a Workspace its rule would add it to (ADR 0128)
```

- A Workspace holds a list of repo folders and can span several repos.
- Sections default to one per repo (`kind = repo`). Users can add custom Sections (`kind = custom`, no
  repo) and drag Sessions between Sections (M2 step 29: drop on a Section's header or any row in it; the
  row context menu's "Move to" does the same from the keyboard).
- A Section is moved by dragging its header (ADR 0209, `SectionReorder`): the header floats over the list, every Section
  folds, and the list shows `SectionReorder.order` with a gap where it would land. The drop calls `moveSection(_:toPlaceOf:)`
  once: after that Section when moving down, before it when moving up (`section.sortOrder`). VoiceOver has Move Up and
  Move Down on the header.
- Any Section can be collapsed from its header (name and chevron; ADR 0108), remembered in the app's defaults
  (`sectionsCollapsed`); its Sessions then leave the list and the arrow keys skip them.
- A Session can be renamed (Rename Session… in the row's menu and the Session menu; `session_name`, ADR 0187). The name
  is the app's only and wins over the transcript's titles until Use Original Name.
- Any Section can be renamed or deleted (header menu, with a confirmation). Deleting takes its Sessions out
  of the Workspace; a repo Section also takes its folder out (`deleteSection`, ADR 0049).
- Deleting a Workspace (its editor) asks first: its Sections go, its Sessions leave it, nothing on disk changes.
- New Sessions (ADR 0047): the sidebar bar's New Session (⌘N) preselects the folder picked last in the open Workspace
  (`preselectedFolder(in:)`, ADR 0185; before any pick, one of its own folders); a Section's + preselects the
  Section's `defaultFolder` (else its repo). The folder picker in the new Session screen's environment card (ADRs 0185, 0199) changes it until the first prompt
  (recent folders, a typed or pasted path, Open Folder…, No folder). At the first prompt (`AppModel.commitDraft`) No folder gets a
  scratch folder under the app's support folder; the Session is filed by a manual move: into the Section
  it was started from (which remembers the folder), else the folder's Section (the folder is added as a
  repo when no Section has it), else the custom Section "No folder".
- A new Session's branch and model (ADR 0060): under the folder row, a branch row and a New worktree switch (git folders only; the
  checked-out branch read from `HEAD`), their menus in `DraftMenus`; the model is picked under the composer's field (ADR 0103). The model is stored as the Session's at the first
  prompt and passed as `--model`. The model, effort and mode picked last in any Session start the next new
  Session (ADR 0156; Plan and Bypass excepted), and each Session keeps its own mode across restarts like its model and effort; one with no effort or mode of
  its own shows and starts with the last picks. The branch applies at the first prompt
  (`DraftCheckoutCoordinator.checkOut`, before `commitDraft`): `git switch` in the folder (refused with tracked changes or
  while another of our Sessions runs or starts in the repo, which each start holds from its checkout until it's over; the prompt returns to the composer. If the folder or branch is changed
  while git works, the last choice counts and the folder that was left gets its branch back), or with **New
  worktree** a `git worktree add` in the repo's `.claude/worktrees/<name>` on a new branch `appname/<name>` (ADR 0204:
  `RepoWorktrees.name`, from the first prompt's words and the Session's ID; `GitRepo.excludeWorktrees` first adds the folder
  to `info/exclude`). A branch the user named in the menu ("Create …", `NewSessionDraft.base`) is made then too, with `git switch -c` or as the
  worktree's branch under its own name. The worktree is the cwd; the Session files under the repo's Section.
- The app gives a folder its branch back only while the switch is surely its own to undo. Once the folder has uncommitted changes, or another Session
  runs or starts in it, the app leaves it: **a folder that stays on the new branch then is intended, not a bug.** It never forces, stashes or tries
  again. A banner says so (`DraftCheckoutCoordinator.notices`) and stays until it's closed, whatever starts or fails meanwhile.
- Worktrees (ADR 0061): Session ▸ Worktrees… lists the worktrees the app made (`AppWorktree.list`: the
  paths in the defaults' `madeWorktrees`, and the support folder's `Worktrees/`, used before ADR 0204), each with its Session (by cwd), changed files and branch-only commits (git runs when the sheet
  opens). Remove runs `git worktree remove` (with `--force` after asking when files changed), then
  `git branch -d`, keeping a branch with commits of its own. The Session card shows "<repo> (worktree)", for
  worktrees other apps made in `.claude/worktrees` too.
- `FolderActions` (AppUI, ADR 0204): Show in Finder, Open in Editor (the installed ones of `CodeEditor.all`) and Copy Path, for
  a Session's folder (row menu, Session menu) and in the Worktrees list.
- "Remove from “Workspace”" (row menu) deletes the assignment: the Session is Unsorted until imported.

## Accounts (ADRs 0109, 0228)

An Account belongs to one harness (`account.harness`), and each harness has a Default Account (no folder). `workspace_account` holds a Workspace's choice per harness;
no row means the default one. `workspace.accountId` is from before that and unused. What differs is behind `HarnessDriver` ("Its Accounts"): which folder a file is in,
the environment, the login. The rest of this section is Claude Code's; **Codex's:**

- The folder is `CODEX_HOME`, always set for the child. It must exist, as Codex doesn't start without it; one that is another Account's under another spelling
  is refused, since Codex goes by the real path.
- **Log In…** starts a `CodexHelper`, opens Codex's page in the browser and waits for `account/login/completed`; Cancel ends it. One at a time, the last
  one clicked (`AccountStore.browserLogin`). A running process keeps the login it started with, so the Account's idle ones are stopped, and one at work starts again before
  its next message (`AccountStore.outdatedProcesses`).
- **Status** comes with every Session's start and with Check (`CodexLogin.status`). Without a login, or when a turn is refused with 401, the same banner shows as for Claude Code.
  With an API key the row says so, and Plan usage says there are no limits.
- `CODEX_ACCESS_TOKEN` in the app's environment wins over every Codex Account, and the banner says so. `OPENAI_API_KEY` and `CODEX_API_KEY` don't.

Code: `AccountRecord`, `SessionIndexStore.addAccount` / `removeAccount` / `setWorkspaceAccount` (SessionIndex),
`ClaudeConfigFolder` (AppCore), `AccountAuth` (Runners), `AccountStore` (AppUI: `account(of:)`),
`AccountPicker`, `NotLoggedInBanner`.

- An Account is a name and a CLI config folder, passed to every `claude` the app spawns for it as
  `CLAUDE_CONFIG_DIR`. The **Default Account** (no folder) leaves the variable unset, so the CLI uses
  `~/.claude`; it can't be removed. Migration `v14-accounts` puts every Workspace on it.
- A folder is stored as typed (`ClaudeConfigFolder.storedPath`: `~` expanded, nothing else changed) because
  the CLI uses the string as given and keeps the login per string. New Account takes the path as text, so it
  can match the terminal's `CLAUDE_CONFIG_DIR` exactly; Choose… only fills it in. Each folder belongs to at
  most one Account.
- **Which Account a Session uses:** the one whose folder holds its file (`HarnessDriver.account(owning:)`). Drafts, new Sessions and
  forks take the Account they were started under (`AccountStore.begin`, for the harness picked; forks and side chats, their parent's).
  The Workspace's Account only picks the Account of new Sessions. When a Session's Account isn't its
  Workspace's, the Session card says so (a person icon and the Account's name).
- The Workspace card shows the names of its Accounts that aren't default ones after the Workspace's (`AccountStore.names(of:)`); so does each row's
  summary in the Workspace menu.
- **Editing:** the Workspace editor's Account row, one per harness set up on this Mac: the picker, New Account… (name and a folder from the system
  open panel, which can create it; the app writes nothing into it), and for the selected Account its folder,
  login state, Check, Log In… and Remove…. Removing deletes only our row; its Workspaces go back to the Default
  Account, the folder and its login stay.
- **Login:** Check runs `claude auth status --json` under the Account (on request only). Log In… opens
  Terminal with a script in `<support>/Login/` that exports the Account's folder, shell-quoted (unset for the
  Default Account), and runs `claude auth login`. The Account is then pending: checked again each time the app
  becomes active until it reads logged in, with "Done? Check Again" in the row. A headless turn whose reply
  carries `error: "authentication_failed"` raises the "Not logged in to …" banner with Log In….
- **Environment logins** (`CredentialEnvironment`, read once at launch from the app's environment, no
  process): when one is set, a dismissible banner over the Session and the Account row say it overrides every
  Account. A status check reporting an environment method says the same.
- Per Account: transcripts, the live-session registry (session lock, working state), `.claude.json` (MCP
  servers), user-scope commands, skills and plugins, and Plan usage (of the selected Session's Account, ADR 0227).

## Membership (ADR 0049)

A Session is in a Workspace only when it was put there: started in the app (filed at its first prompt; a
fork made here joins its parent's Section, `ForkCoordinator.file`), imported through Session search, or moved
or dragged into a Section (`moveSession`). Nothing is assigned by folder: Sessions from the desktop app or
a terminal stay Unsorted, even in a folder a Section has, unless the Workspace opts in (Membership rules, below). A repo Section's folder only steers filing (new
Sessions and imports in that folder go there) and its +.

- **Unsorted is the absence of membership**: no `session_assignment` row, and no Workspace's rule adds the Session (ADR 0128).
- `session_assignment` has no foreign key to `session`: the index part may be rebuilt, but assignments are
  user data and must survive that. It cascades from `section` and `workspace`.
- Paths are compared standardized and symlink-resolved, with `/private/tmp` ≡ `/tmp` (`PathNormalizer`).
- Migration `v11-workspace-membership` sent the old folder auto-assignments back to Unsorted, keeping those of
  Sessions the app ran headless (`sdk-cli`), and dropped `session_removal`.

### Membership rules (ADR 0128)

Code: `MembershipRule`, `Membership.with` (SessionIndex, `Membership.swift`); the toggle in `WorkspaceEditor` (AppUI).

The above is the `chosen` rule, every Workspace's default. A Workspace stores its rule's id in
`workspace.membership`; the rules are a registry (`MembershipRule.all`), each an SQL query of candidates
(`sessionId, workspaceId, sectionId, depth`). An unknown id reads as `chosen`.

- **`folders`** ("Show Sessions from other apps" in the Workspace editor): also every Session whose cwd is a repo
  Section's folder or inside it, in the deepest such Section. `sdk-*` entrypoints (scripted runs) are left out.
- **Computed when read, never stored.** `Membership.with` is a `WITH` clause defining
  `membership(sessionId, workspaceId, sectionId, manual)`: the assignments (`manual` 1), then each rule's candidates for
  the Workspaces using it (`manual` 0), minus assigned and excluded Sessions, one per Session (deepest folder,
  then the Workspace's order). Every reader goes through it: the sidebar, Workspace counts, Unsorted, Session
  search, `assignment(of:)` (so forks, the attention dots and the idle-stop offer see synced Sessions too).
- An assignment wins. `removeSession` deletes the assignment and records an exclusion; `moveSession` clears it.
- Turning the rule off, deleting a repo Section or removing its folder takes the synced Sessions away; nothing to
  clean up. GRDB's observation tracks `workspace`, `section` and `session_exclusion`, so the sidebar follows.
- Folders are compared as stored (the JSONL's cwd against the normalized repo path), in SQL, without resolving
  symlinks.

## UI

- Selecting another Workspace swaps the whole sidebar. Its first snapshot is read when its observation starts
  (`.immediate`: at launch and on a switch), so the window's first frame and a switch show the Workspace at once; later
  changes arrive asynchronously (ADR 0167).
- Sessions needing attention in *other* Workspaces show as a dot on the Workspace card and beside their
  Workspace in the Workspace menu (ADR 0090).
- Sidebar: one `Section` per Section of the current Workspace. Unsorted isn't listed (ADR 0046): the
  File menu's **Import Session…** (⇧⌘I) opens Session search on Unsorted. Rows come from `SessionSummary`
  (prompt text cut to 160 characters in SQL).
- Nested Sessions (ADR 0205) join their parent's Section and are listed under it with its forks, one level deep, oldest
  first (`ForkFamilies.group(_:parents:)`, `AttentionStore.families`). One whose parent isn't in the Section stands alone.
- A row (`SessionRowLabel`, ADR 0180) has two lines: the title, forks chevron and cache ring, then the time since
  `lastActivityAt` ("5m ago", `RelativeTime.ago`) and the PR badge. The time is a `TimelineView` on
  `RelativeTime.Schedule`: an entry only where the label changes (each minute in the first hour, hourly for a day,
  daily for a week), 1 ms after the boundary, ending on `.distantFuture` (a finite schedule that runs out makes
  SwiftUI poll every frame; read-model.md). `lastActivityAt` is read to the minute, so all rows move on together.
- A row with pull requests (ADR 0177) shows `PullRequestBadge` at the end of its second line: the PR glyph in the most active
  state's colour (open, then draft, merged, closed; `PullRequestLook.summary`) and the count when there's more than
  one. Hovering it for a moment opens `PullRequestList` in a hover card beside the sidebar (`hoverCard`, a
  borderless child panel without an arrow; ADR 0177): each PR's title, state, `repo #N` and lines added and
  removed; a click opens it in the browser and closes the card. When GitHub couldn't be asked, the list says why (no `gh`, signed out,
  rate limit). The data is `PullRequestsModel.bySession` (read-model.md, "Pull requests").
- The Workspace switcher is the **Workspace menu** (`WorkspaceMenu`), a popover from the Workspace card at the
  top of the sidebar (⇧⌘O): the Workspaces in their order (⌃1…⌃9) with their sizes, then New Workspace… and
  Manage Workspaces… (ADR 0208). The Workspace editor is a sheet with the name, repo folders (a Section per folder) and
  suggestions (the most used cwds among Unsorted Sessions).
- With no Workspace yet, the main area offers New Workspace…; while a Session shows there, the sidebar does instead.
- Switching Workspaces offers to stop idle processes in the Workspace being left (M2).

## Naming

"Workspace", deliberately: not "Project" (collides with `~/.claude/projects`), not "Context" (the context
window), not "Space" (macOS Spaces). See the [glossary](../product/glossary.md).

## Workspace card (ADRs 0090, 0208; replaced the jump bar of M2 step 27)

Code: `WorkspaceCard`, `WorkspaceMenu`, `WorkspaceTile`, `WorkspaceManager` (AppUI, `WindowChrome.swift`).

- The card shows the Workspace's tile (a color by position, its initial) and name. The menu's "N folders · M Sessions"
  come with the sidebar snapshot (`folderCounts`, `sessionCounts`), for every Workspace.
- ⌃1…⌃9 (Go menu) switch to the Workspace at that position. ⌘K finds any Session in any Workspace.
- The Workspace editor sheet is model state (`workspaceEditor`), opened from the menu or the empty sidebar;
  Manage Workspaces (`showWorkspaceManager`) lists every Workspace and opens the editor over itself.

## Leaving a Workspace (M2 step 30)

Code: `WorkspaceStore.offerToStopIdle(leaving:)`, `LeftBehindBanner` (AppUI).

When the user switches Workspace and the one they left still has idle Runners (process alive, no turn in
progress), a floating banner says how many and offers **Stop Them** or **Keep**. Nothing stops without the
yes; a Runner whose turn started in the meantime is skipped. Busy Runners are never offered. The idle
timeout still applies either way.

## Session search (ADR 0046)

Code: `SessionSearchView`, `SessionSearchModel`, `SessionSearchRanking` (AppUI);
`SessionIndexStore.searchableSessions` (every Session but Automated runs, with its assignment).

- Opens with ⌘K or the header's magnifier (This Workspace), and ⇧⌘I or the File menu's Import Session…
  (Unsorted). Scopes: This Workspace, All Workspaces, Unsorted, cycled with ⇥ or the scope button beside the
  field (ADR 0094). Rows show the Attention dot and the matched prompt with the query's words marked.
- Ranking: fuzzy, word by word, over name, folder, branch and Section label (names count most); then
  Sessions whose prompts match the full-text search, showing the matching prompt.
- Nothing is read or ranked on the main thread. The dialog reads the Sessions and Sections once, when it appears
  (`SessionSearchLibrary`), and each change of the query or scope runs through `LatestQuery`: the query before it is
  cancelled (SQLite is interrupted) and its answer dropped. The last results stay until the new ones are in; Return
  and the arrow keys pressed meanwhile wait for them, in the order pressed, so Return never opens a result of an earlier query. Typing on,
  or closing the dialog, takes a waiting Return back.
- The preview reads the highlighted Session's JSONL into a `TranscriptModel` and shows its last 40 rows,
  without the fork button.
- Open switches Workspace when needed. Opening an Unsorted Session imports it first (ADR 0046), so the open
  Session is always in the sidebar. Import is `moveSession` into a Section of the current Workspace, or
  `addRepo` with the Session's folder. The default follows the new-Session rule (ADR 0046,
  `SessionSearchModel.importTarget`): the folder's repo Section, else "No folder" for scratch folders, else
  a new Section for the folder. The preview's button names it ("Open in “…”"); its menu picks another Section.
- Forks carry a branch symbol and "fork" in the list, and "fork of “…”" in the preview (`originalOf`, from
  `ForkFamilies` over all Sessions).

## Automated runs (ADR 0038)

Code: `RunClassifier` (SessionIndex).

- A Session whose cwd is in a temp folder is an Automated run. It's never assigned and never shown: not in a
  Section or Unsorted, and not in Unsorted or Workspace counts.

## Forks (ADR 0039)

Code: `ForkFamilies` (SessionIndex), `FamilyRows` (AppUI).

- Sessions sharing a `rootUuid` (the uuid of the first user line) are one family. In each list (a Section,
  Unsorted) the family's oldest file (`bornAt`) keeps its place and the others are listed under it, oldest
  first, one level deep. A member whose original is in another list stays on its own there.
- Forks are indented rows under the original, shown and hidden by a chevron after its title (ADR 0108). They
  show by default; a collapsed family opens when one of its forks is selected.
- "Fork Session" (row menu, Session menu) and "Fork from Here" (hover button on a reply) start a pending
  fork in the composer; the sidebar keeps it under the parent's Section until the first prompt creates it.
  A fork runs on its parent's model: the one chosen for it, else the one its replies came from (ADR 0175).
- A pending fork's transcript is a preview of its parent's, up to where the fork cuts it; the fork's own file
  replaces it once the first prompt made it (ADR 0176). "Forked from <parent>" sits under the last row a fork
  copied; the name opens the parent. The parent of a fork not made here is worked out from the index
  (`SessionIndexStore.forkOrigin`): the oldest older member holding the fork's last copied prompt.
