# Adding a harness

A recipe for a third agent CLI beside Claude Code and Codex, from the code as it is (ADRs [0222](../decisions/0222-one-driver-per-harness.md), [0223](../decisions/0223-a-registry-of-harnesses-and-events-from-drivers.md), [0232](../decisions/0232-features-own-their-state.md)).
How the parts work together is in [runners](runners.md), "Harnesses behind the composer". Codex is the example to copy: it was the second one.

**The rule:** shared code never asks which harness it has. It asks `driver(of:)` a question, `has(_:_:)` for a property, or an optional part. If none
can answer, the protocol lacks a question: add it there, and the compiler shows what every driver has to say. `HarnessLeakTests` fails otherwise.

An existing behaviour for a new harness needs no ADR. The facts file and a line in runners.md do.

## 1. Facts first

Write `docs/architecture/<name>-facts.md`, as [codex-facts](codex-facts.md): the version, how each fact was checked, and at least:

- **Files:** where transcripts are, what one is called, which Session it belongs to, when it appears, whether a conversation can move to another file.
- **Lines:** what a prompt, a reply, a tool call and its result look like, and whether their IDs are the ones on the wire: live rows go by them.
- **Process:** how it's driven, who chooses the Session's ID, how a turn starts, ends and is stopped, what ends with the process.
- **Start:** new, resumed, forked, rewound, and which settings are read only then.
- **Requests:** every kind it can ask, and the answer each takes. One that's never answered hangs the turn.
- **Accounts:** the folder variable, how a login works, which environment variables win over it.

Probe with sessions that aren't saved, or delete them. Its folder is read, never written (core principle 2).

## 2. The name

`Harness` (AppCore): a case, `name` and `agentName`. Its raw value is stored in the index and the defaults, so it never changes. The compiler then
lists the switches to complete.

## 3. Reading its transcripts (ReadModel)

1. A decoder from its lines to `TranscriptEntry`, as `CodexDecoder`. Lenient: what isn't known becomes an "unsupported" entry, never an error.
2. A case of `TranscriptFormat`, and of the decoder in `TranscriptFileReader`. Offsets stay places in the file.
3. Fixtures from `scripts/make-fixtures`, never a real transcript.

`TranscriptOutline` groups entries whatever they came from. Two `codex:` metadata lines are known there; prefer an entry to a third.

## 4. The index and the watchers (SessionIndex)

A `TranscriptSource`, one for each Account's folder: which files there are, and which changed ones are its own. A harness that names its files by the
Session's ID needs no more (`ClaudeProjects`). One that picks its own IDs also says whose a file is, what its beginning tells (`FirstLook`), which of two
files is the later one, and the names given in it (`CodexHome`). `SessionIndexer` takes the list from `HarnessRegistry.sources` and asks no harness's name.
A watcher of its own is needed only if `ProjectsWatcher` can't tell when it works (`CodexWatcher`).

Its Default Account is added when the index is opened (`addMissingDefaultAccounts`); no migration.

An ID the harness picks itself goes in `harness_thread` (`noteThread`); `HarnessStarted.thread` carries it there. It has to be unique within
the harness only (ADR 0235). A Session that wasn't started here goes by that ID itself (`session.id`): if it isn't a UUID, it may be another
harness's too. Solve that first, for instance with a prefix there (ADR 0235, "Limitation").

## 5. The Runner (Runners)

A `ChatRunner`: `start`, `send`, `interrupt`, `shutdown`, `respond`, `perform`, `pursue`, and `RunnerEvent`s for what happens. It has no UI and knows
nothing of AppUI. Take the launcher as a protocol (`CodexLaunching`), so tests run it in memory.

- Every process goes through `ProcessSupervisor`, with the Session lock taken before it starts.
- `capabilities` says what a running one can do; the UI adapts to that.
- Each request gets an answer, also those without a card: refuse, and say so.
- What it can't do throws; it never does nothing silently.

## 6. The driver (AppUI/Harnesses/<Name>)

`HarnessDriver` is the list of what shared code asks. In the order that's easiest to get running:

| Part of the protocol | What to know |
|---|---|
| Its files | `sources` lists every Account's, the default one's first. `owns` and `sessionID(ofFile:)` go by the folder, never the file's name. `writesMeanWork` is false only if it can say when a turn ends. |
| Running | `checkInstalled` throws before a draft is settled. `prepareStart` reuses the Session's last Runner. `connect` listens before the start, `started` returns what must be done before the first prompt, and `remember` keeps it once the index has it. |
| Mode, model, effort | Picks are the driver's to keep: per Session, and the last one for the next Session. Bypass never starts another one. |
| New Sessions | `begin`, `commit` and `inherit` (a fork, a side chat, a nested Session). |
| Commands | What `/` offers. Only what a part or the Runner does. |
| Forks and rewinds | What can't be done throws a `HarnessRefusal` with the reason. |
| Accounts | Which folder a file is in, the environment, the login. |
| A nested Session's | The names the agent uses for modes, models and efforts. |

A driver reads the app through `HarnessContext` and tells it things as a `HarnessEvent`. It changes nothing else.

Then in `HarnessRegistry`: make the driver, attach it, and add it to `driver(_:)`; the rest goes over `Harness.allCases`. `AppPaths`
has its default folder, `Resources/HarnessIcons/<raw value>.svg` its icon.

## 7. The optional parts

Return `nil` until it works. A part that's there is offered; there's no flag beside it. The protocols are in `HarnessParts` and `HarnessConnectors`.

| Part | Gives | Without it |
|---|---|---|
| `connectors` | MCP servers: status, switches, sign-in, permissions | no Connectors in the Session's card, no `/mcp` |
| `contextReport` | `/context` | the meter still works, from the transcript |
| `terminal` | the TUI in the app, and commands the app doesn't know | unknown `/words` are sent as prompts |
| `remoteControl` | following it from the phone or the web | no switch |
| `fileRestore` | "Rewind Conversation and Code" | the dialog says files stay |
| `planMode` | `/plan` and the plan's card; it answers a plan its own way, by a decision or a message, and must not write unasked (ADR 0236) | don't offer `/plan` |

`HarnessFeatures` is for differences nothing has to be done for, such as whether its files name the branch.

## 8. What it gets for free

Shared code is told the Session and asks its driver, so nothing is written for these: one start at a time and prompts in order (`RuntimeCoordinator`,
`PromptCoordinator`), drafts and worktrees, forks and rewinds around the driver's cut, side chats, nested Sessions, goals, attention, notifications, usage by login,
code comments, quotes and images.

## 9. Tests

- `HarnessContractTests` runs for every `Harness` case without a line added. Start with it failing.
- `HarnessLeakTests` and `FeatureOwnershipTests` keep shared code free of its name and of the whole app.
- Its own, with an in-memory process as `FakeCodex`: a turn, a stop, each kind of request, a start that fails, resume, fork, rewind.
- Decoder tests on the fixtures.

## 10. Before it's offered

By hand, on a real login: a turn with an approval, a stop in the middle of a command, a rewind, a fork, quitting while it works, a Session that was
begun in its own TUI, and no login at all. Problems found go in the facts file.
