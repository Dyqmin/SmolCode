# Glossary

These terms are **binding**: use them exactly, with the same meaning, in docs, code (type names,
identifiers, comments) and UI copy. If a new concept needs a name, add it here first.

## Account

A login of one harness that the app runs Sessions under: a name and that harness's folder, passed to `claude` as `CLAUDE_CONFIG_DIR` and to
`codex` as `CODEX_HOME`. Each Workspace uses one Account per harness for its new Sessions; a Session always runs under the
Account whose folder holds its transcript. Every harness has a **Default Account**, which always exists: `~/.claude` (the variable unset) and `~/.codex`.
Not "Profile" (that's the simulator's harness profile). Code: `AccountRecord`, `AccountKey`. ADRs 0109, 0228.

## App tool

A tool the app itself serves to the Sessions it runs headless (ADR 0142), as an MCP server inside the app.
The first is `wrap_up`, which draws the Next step card; `get_status` reads the Session's pull requests (ADR 0178);
`start_session` starts nested Sessions (ADR 0205) and
`message_session` sends them follow-ups (ADR 0206). Codex gets them without an MCP server (ADRs 0215, 0216, 0219).
Not a Connector: it isn't listed with them. Code: `AppTool`, `AppToolRegistry`, `AppToolNames`.

## Attention state

How much a Session needs the user. One of four values: **needs you**, **working**, **done but not
reviewed**, **idle**. "Needs you" interrupts. Shown as a filled dot (color; idle has none) that
pulses while waiting (ADR 0067, 0078). A Session also needs you when its last turn ended blocked on the user's
answer (a Next step with `blocked`, ADR 0144). A Session is working from Return, while its process starts (ADR 0172).
Code: `AttentionState`, `AttentionDot`.

## Automated run

A Session another Session started without the user, recognised by a cwd inside a temp folder (typically
`claude -p` from a Claude session's scratchpad). Hidden everywhere: never in Sections, Unsorted or prompt
history. Code: `isRun`, `RunClassifier`. ADR 0038.

## Cache ring

A thin ring around a Session's Attention state dot that shows the *estimated* prompt-cache warmth: the time
since the last API response, measured against the cache TTL (5 minutes or 1 hour, read from
`usage.cache_creation`). It is independent of whether a process is running.

## Capability

One thing a Strategy can do (`streamingDeltas`, `nativeApprovals`, `nativeComposer`, `embeddedTerminal`).
The UI adapts to Capabilities, never to a concrete Strategy type. Code: `StrategyCapabilities`.

## Chip

An accepted command shown as a token at the leading edge of the composer: a separate view to the left of
the text view, not a text attachment. It serializes to `/name args` on send.

## Component registry

The set of native building blocks (session list, transcript, terminal, composer, context
meter, Files panel, …) that a Layout can place. Code: `ComponentRegistry`, `ComponentID`.

## Changes

The side pane's tab with the files a Session changed (the **Session list**) or that differ from git's `HEAD` (the **Git
list**), each with its added and removed lines; **Session · Git** switches between them. Opened, a file shows its diff in
the code viewer, in a **diff tab** of its own, with its unchanged lines folded into bars that show them when clicked (or the
whole file). Session ▸ Show Changes (⇧⌘D). Read-only. Code: `ChangesPanel`, `AppModel.changedFiles`, `FilesModel.Mode`,
`FilesModel.TabID`, `LineChanges`, `LineFolds`, `FileChanges`, `GitChanges`. ADRs 0145, 0196.

## Task list

The checklist Claude keeps while it works: items that are pending, in progress or done. Rebuilt from the
transcript (the desktop app's `update_plan`, the CLI's `TodoWrite`, `TaskCreate` and `TaskUpdate`); the newest
one shows in the transcript, only while its turn runs, like the desktop app. Not a Plan (plan mode's proposal,
the Plan view). Code: `TaskList`, `TaskListItem`, `TaskLists`, `TaskListView`. ADR 0104, 0105.

## Plan comment

A note on text selected in a proposed plan (the Plan view). Plan comments go with **Revise**, quoted as
`On selected text:`, and the agent keeps planning. Code: `PlanComment`. ADR 0072.

## Plan view

The main surface that shows a plan the agent proposed (`ProposedPlan`), in place of the transcript, with Reject, Revise…, Accept and, where the harness has it, Accept and use auto mode. Component `planView`. ADRs 0072, 0236.

## Side chat

A fork of a Session made to ask something on the side, like the desktop app's Side chat. It knows the
conversation so far and can use tools, and nothing in it changes the Session. It isn't listed in the sidebar (ADR 0100):
it opens as a tab of the side pane
beside its Session (⌘;, `/btw`), and a quiet marker in the transcript shows where it branched. Code:
`SideChatMarker`, `SideChatPanel`. ADR 0074; for Codex, ADR 0220.

## Side panel

A panel beside the Session that opens and closes, slides, and keeps its own width: the side pane, Debug. The
Session's own panel is the primary one: always there, as wide as what's left. Code: `SidePanel`, `PanelState`. ADR 0193.

## Side pane

The side panel that holds Files, Changes, terminals and side chats as tabs, one showing at a time. Its tabs are **pane tabs**: Files,
Changes, and one per terminal and side chat. An open file or diff has a tab in the row below them. **Maximized** (⇧⌘M), it covers
the Session's panel. Code: `SidePane`, `SidePaneTab`, `SidePaneState`, `PanelCover`. ADRs 0194, 0195.

## Floating composer

The composer over a maximized Files or Changes tab: a small bar that grows into the whole composer when clicked and shrinks on a
click outside it, Esc or Send. It holds the same message as the Session's composer. Code: `FloatingComposer`, `ComposerDraft`.
ADR 0200.

## Files panel

The side pane's tab that shows a Session's folder, like the desktop app's: a header with a tab per open
file and the shown file's path as segments (each lists its folder), then a read-only code viewer and the folder's
tree, which can be hidden. The tree shows every file; those git ignores are dimmed (ADR 0203). Session ▸ Show Files (⌘⇧E). It never
edits: Open in Default App hands a file over; Code comments and Attach as Context send code to Claude. Component
`filesPanel`, now a pane tab's ID. ADRs 0112, 0113, 0194, 0203.

## Find in Files

The dialog that searches the text of the selected Session's folder with ripgrep (Session ▸ Find in Files…, ⌘⇧F,
or the Files panel's 🔍): a field with Match Case, Words and Regex, the matching lines, and the highlighted one's
file below. ↵ opens it in the Files panel at that line. Code: `FindInFilesView`, `FindInFilesModel`,
`ContentSearch`. ADR 0118.

## Code comment

A note on a line, or lines, of a file in the Files panel, sent with your next message (or alone) so Claude knows
which code you mean. Hover a line and click **+** in its gutter, or right-click a selection ▸ **Add Comment**; the
comment waits under its last line ("Added to prompt") and as a chip above the composer. Not a Quote (text from a reply) and not a Plan comment. Written in the desktop app's
format (``In `path` at line N:`` or ``at lines N-M:``, the lines in a code block, the note). Code: `CodeComment`,
`CodeCommentText`, `PromptComments`. ADRs 0114, 0115, 0116.

## Quote

Text selected in a reply, sent in front of your next message so Claude knows what you mean. Right-click a
selection: **Quote** puts it above the composer, **Ask in Side Chat** opens a new side chat with it. Written in
the desktop app's format (`<!-- reply 1 -->` and `> ` lines; `<!-- attach -->` in a side chat), so both apps show
it as a quote. Code from the Files panel can be quoted too: right-click a selection ▸ **Attach as Context**, sent as
an Excerpt with its file and line (`<!-- attach: /path/file.py:L17 -->`). Code: `PromptQuotes`, `QuoteChip`,
`CodeExcerpt`. ADRs 0110, 0117. A whole file goes with right-click a file in the tree ▸ **Attach as Context**: an
`@path` mention, shown in the composer as a token with the file's icon and name (`FileMentions`, ADR 0141).
Images go with a message too: paste, drop or pick them, and they wait above the field as thumbnails; sent as
image blocks and shown above the prompt (`PromptImage`, `ShownImage`, ADR 0170). Editing, rewinding to or
forking from a prompt keeps its images (ADR 0182).

## Dictation

Speaking into the composer: the mic left of Send records, an engine transcribes on this Mac, the text is
tidied and waits in the composer. Never sent by itself. ADR 0062.

## Fork

A Session that started as a copy of another Session's conversation (all of it, or up to one reply) and then
went its own way. In the sidebar it's listed under the original. Made by the desktop app, `claude --resume
<id> --fork-session`, or the app's "Fork Session" and "Fork from Here". Code: `SessionLaunch.fork`,
`ForkFamilies`, `rootUuid`. ADR 0039. Forks start from a reply or from your message (the hover bars, ADR 0059).
A fork shows the conversation it copied, with "Forked from <parent>" where it branched, from the moment it's made
(`ForkPreview`, `ForkOrigin`, ADR 0176). A Codex Session is forked between turns only (ADR 0218).

## Rewind

Continuing a Session from before one of your messages: the conversation after it is set aside (it stays in the
file as an old branch and isn't shown), and optionally the files Claude changed since are restored. **Edit**
is a Rewind (conversation only) that sends the changed message at once. The same Session continues; a Fork
makes a new one. Code: `SessionLaunch.rewind`, `FileRewind`, `PendingRewind`. ADR 0059.
A Codex Session is rewound by whole turns, its files stay as they are, and the thread goes on in a new file (ADR 0221).

## Goal

What a Session works towards, turn after turn without being asked, set with `/goal`. It's running, paused, met, or waiting for a turn to end; only the
user starts it. The harnesses have goals of their own, which the app sets and halts. Code: `SessionGoal`, `GoalsModel`, `ChatRunner.pursue`. ADR 0226.

## Harness

The agent program that runs a Session: Claude Code or Codex. A Session keeps its harness for good. Each has two adapters: a live one (a
Runner) and one for its files (a decoder for the Read model). In the UI it goes by its name ("Codex"), never "harness".
A new Session's is picked in the model menu; its logo is in front of every Session's name. Code: `Harness`, `HarnessIcon`,
`ChatRunner`. ADR 0213.

## Layout

A data file (JSON) that arranges components from the Component registry into a UI. The default UI is itself
a Layout. Not to be confused with SwiftUI or Auto Layout.

## Ledger

The app's persistent record of every process it spawned: Session, pgid, pid and start time. Written on
spawn; an entry is removed on confirmed exit. Used by the reaper and the audit. Code: `ProcessLedger`,
`LedgerEntry`.

## Marker

The environment variable `SMOLCODE_SESSION=<session-id>` set on every process the app spawns. Children
inherit it, so the audit can find leaked processes even after they've been reparented. The audit also
recognizes the Marker of earlier builds, `APPNAME_SESSION` (ADR 0080).

## Membership rule

How Sessions get into a Workspace, chosen per Workspace: `chosen` (started in the app, imported or moved; the
default, ADR 0049) or `folders` ("Show Sessions from other apps": also every Session in the Workspace's folders).
What a rule adds is computed when read, never stored. Code: `MembershipRule`. ADR 0128.

## Nested Session

A Session Claude started from another one, its **parent**, with a brief of its own (ADR 0205). An ordinary Session
otherwise: it can be opened, steered and stopped, and is listed under its parent in the sidebar. It starts when the user
asked for it, from an **offer** ("Start this in its own Session?", unless the user chose "Don't ask again", ADR 0210) or from a **Suggested task** card. When its turn ends, a
**note** takes its report to the parent. The parent's Claude can send it a **message**, and its approvals and questions
can be answered in the parent too (ADR 0206). Usually it knows only its
brief; it can also start as a Fork, with the parent's conversation, and does in a **hand-off**: Claude moves the task it's in
the middle of to a nested Session, to answer the user's message about something else (ADR 0211). Not a subagent (which lives
inside one turn). Code: `NestedSessionRecord`, `NestedSessionsModel`, `NestedCard`, `NestedBrief`.

## Next step

The card at the end of the last turn when the agent leaves the user a decision: its recap, one question, and one or
two answers to click (a click sends the answer as the next message). From the desktop app's `wrap_up` call; a
turn with only a recap shows none. An earlier turn's stays in its place, collapsed to its question (ADR 0148).
Code: `NextStep`, `NextSteps`, `NextStepCard`, `PastNextStepView`, `TranscriptRow.nextStep`. ADR 0143.

## No folder

A new Session started without a folder: at its first prompt it gets a scratch folder of its own in the app's
support folder, and it's filed in the Section "No folder". ADR 0047.

## Picker

The single searchable-list component anchored to the composer, with a pluggable data source and actions.
It's used for commands and prompt history. There is exactly one
Picker component.

## Read model

The JSONL transcripts under `~/.claude/projects`, plus our derived SQLite index. It's the source of all
displayed state. The app reads it and never writes it.

## Remote Control

Continuing a Session that runs on this Mac from claude.ai/code or the Claude phone app. While it's on, the
Session's process stays alive (pinned). ADR 0064.

## Runner

The object that runs one Session using one Strategy: it starts, sends, interrupts and shuts down the
`claude` process. Code: `SessionRunner` (protocol).

## Section

A space for Sessions inside a Workspace, not a folder. A Section made for a repo receives the new and
imported Sessions in that folder (never others by folder alone); users can create custom Sections, drag
Sessions between them, drag a Section to another place, and delete any Section. Its + starts a Session there, with the folder it used last
preselected. ADR 0047, 0049.

## Session

One Claude Code conversation, identified by its session ID, with one JSONL transcript. A Session can be
running (it has a process) or not. Viewing one doesn't require a process.

## Running command
A shell command the agent started that runs on after its turn: a server, a watcher, a long build. Listed under the composer's field, "2 running", with its own
Stop (ADR 0225). Not a [Shell command](#shell-command), which is the user's own.

## Session search

The dialog that finds a Session by name, folder, branch, Section or prompt text, in this Workspace, in
Unsorted or everywhere, with a preview of its transcript. Opening one in another Workspace switches to it;
opening an Unsorted one imports it into a Section (ADR 0050). Code: `SessionSearchView`, `SessionSearchModel`. ADR 0046.

## Connector

A source of tools the agent can use in a Session: an MCP server from the harness's config (`~/.claude.json`, `.mcp.json`; for Codex `config.toml`),
from a plugin, or a claude.ai connector. Each harness has its own. Switched on or off **per folder** (every Session in it shares the state) from the Environment card's
**Connectors** chip (ADRs 0134–0136). Managed
(connect, disconnect, add, remove, tool permissions) in the Connectors sheet (`/mcp`). In code the types keep the
CLI's name: `MCPServer`, `MCPSelection`, `MCPServerStatus`, `HarnessConnectors`. ADRs 0129–0136, 0229.

## Environment card

The card at the content's top-trailing corner that says where a Session runs: the environment (this Mac,
"Local"; SSH hosts later), its branch, its Changes, and its Connectors (ADR 0133). Off until ⌘I or
its button in the Session's bar shows it. A new Session always has it, in the center of its screen, with the folder and branch
pickers (ADR 0199). Code: `EnvironmentCard`, `SessionEnvironment`. ADR 0103 (with Usage and Plan
usage, it replaced Session details, ADR 0091).

## Plan usage

The card at the bottom of the sidebar with the limits of the plan the selected Session runs on (5-hour and weekly), one line each: share used,
pace, and time until the reset. Hovering it shows whose plan it is and the details. Code: `PlanUsageCard`, `PlanUsageDetails`. ADRs 0103, 0108, 0207,
0227.

## Usage

The popover from the Session bar's prompt cache timer: context used, the prompt cache's time left, Remote Control.
Code: `UsagePopover`. ADR 0103.

## Workspace card

The current Workspace at the top of the sidebar, in one line (tile, name). It opens the Workspace menu, which
shows each Workspace's size, switches Workspaces (⌃1…⌃9), and creates and manages them. Code: `WorkspaceCard`,
`WorkspaceMenu`, `WorkspaceManager`. ADRs 0090, 0208.

## Shell command

A command the user typed after `!` in the composer (shell mode). The app runs it in the Session's folder,
without the model; its output goes with the next message. Code: `ShellCommand`, `ShellCommandRunner`,
`ShellBlocks`. ADR 0068.

## Strategy

A way of running `claude` for a Session: **embedded terminal** (interactive `claude` in a PTY) or
**headless** (`-p` with stream-json). It's chosen per Session and can be switched between turns. A Runner
implements a Strategy.

## Terminal tab

A plain shell in the side pane, in the Session's folder. It belongs to its Session and runs until its tab is closed. Session ▸ Show
Terminal (⇧⌘T). Not the embedded terminal Strategy, which runs the Session itself ("Open in Terminal", ⌘J). Code:
`ShellTerminal`, `ShellTerminals`, `ShellTerminalPanel`. ADR 0197.

## Unsorted

The Sessions in no Workspace: everything not started in the app or imported, nor added by a Workspace's
Membership rule. Not listed in the sidebar; they're imported through Session search (ADR 0046, 0049, 0128).
Shared by all Workspaces.

## Visual

A diagram or widget the agent drew with the desktop app's `visualize` tool, shown inline in the transcript
("Made a visual"). Code: `VisualRow`, `TranscriptRow.visual`. ADR 0053.

## Workspace

A user-defined sandbox (for example "Client X" or "Side projects") that holds a list of repo folders and the
Sessions started in the app or imported into it (ADR 0049), plus, when it opts in, the Sessions in its folders
(Membership rule, ADR 0128). It can span several repos. It's not "Project" (that collides with `~/.claude/projects`),
not "Context" (the context window), and not "Space" (macOS Spaces).

## Worktree

A git worktree the app makes for a new Session (New worktree in the branch picker): a second checkout on a new
branch, in the repo's `.claude/worktrees`, so the Session doesn't touch the folder's own branch. ADRs 0060, 0204. Listed,
with what removing each would lose, in Session ▸ Worktrees… (ADR 0061).
