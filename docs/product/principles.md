# UI, motion and memory principles

These rules are binding. A change to them needs an ADR.

## Attention

- Four [Attention states](glossary.md#attention-state): **needs you**, **working**, **done but not
  reviewed**, **idle**. "Needs you" interrupts (badge, notification, sound); finishing plays a quieter
  sound only (ADR 0067).
- Each state is a filled dot told apart by color and motion: yellow, pulsing fast (needs you); gray,
  pulsing slowly (working); green, still (done, not reviewed); no dot (idle, the space kept) (ADR 0067).
  Only the two waiting states pulse; Reduce Motion stops both, and the dots then differ by color
  only, so the state is always named in text too (below).
- The same state text appears in the hover tooltip, in the session header, and as the accessibility label.
- A shortcut jumps to the next Session that needs you.
- Stable positions: nothing reorders while the user is looking. Re-sort only on request, or when a Session
  changes state group.
- The Cache ring around the dot updates in small steps every few seconds, never as a smooth drain. Its
  tooltip says that it's an estimate.

## Reading and resuming

- Opening a Session shows its transcript at the end, with nothing floating over it (no Catch-up card; ADR 0122).
- Consecutive tool calls collapse into one step ("Read 6 files · edited 2 · ran tests ✓"). Agent prose and
  questions stay at full weight. **Errors never collapse.**
- The diff is a primary output, alongside the chat.
- Approvals are cards in the "needs you" flow, above the composer (ADR 0092), **never modal dialogs**. Each card shows what will run,
  which files it touches, and the agent's stated reason, next to the buttons.

## Motion

- **One spring** for everything: a theme token in physical terms (mass, stiffness, damping), derived into
  both SwiftUI `interpolatingSpring` and `CASpringAnimation`, so AppKit and SwiftUI parts settle the same way.
- **Morph, don't pop.** The Picker grows from the composer. Typed `/rev` morphs into the Chip. A collapsed
  step opens space first, then its content settles in. The transcript/terminal toggle is one surface
  changing content.
- **Motion responds, never performs.** A slight overshoot on the spring (ADR 0044), but no bouncing or
  shaking. Two exceptions loop: the Attention dot's pulse for the waiting states (ADR 0067), and a running
  step's slow shine over its title (ADR 0105, 0155), which says that something is happening without asking for attention. Both run
  on Core Animation (ADR 0146): a loop costs the app no work per frame.
- **Text arrives calmly.** A streaming reply shows at a steady pace, its newest characters fading in on the
  spring (ADR 0138): no typewriter cursor, no blur or slide per word.
- **Reduce Motion:** when `accessibilityDisplayShouldReduceMotion` is set, the spring token returns no
  animation. It's one switch for the whole app, tested as a first-class path.

## Native feel

How these rules are drawn (surfaces, radii, type, the button family) is in [visual-design](visual-design.md).

- SF Symbols, system font, the theme's accent color (never the system's; ADR 0186), standard menus, focus rings.
- App shortcuts are ⌘-based. When the terminal is focused, every Ctrl/Esc key goes to the TUI.
- SwiftUI for the chrome. `NSTableView` with cell reuse (via `NSViewRepresentable`) for the transcript.
- Minimum macOS 26 (ADR 0022): Liquid Glass (`glassEffect`, `GlassEffectContainer`) for floating chrome, and `glassEffectID` for morphs.

## Memory budget

- **Measured baseline:** an empty window (the scaffold's `NavigationSplitView`, SwiftTerm and GRDB linked,
  nothing indexed) settles at **29 MB** `phys_footprint`, in both Release and Debug. Measured 2026-11-27 on
  macOS 27.2 with `footprint -p` over 3 launches each.
- **Caps** (baseline plus margin, ADR 0012), enforced by the memory tests:

  | Scenario | Cap |
  |---|---|
  | Launch, nothing open (index loaded) | 40 MB |
  | Normal use: 100+ Sessions indexed, one long transcript open | 80 MB |
  | Worst case: plus terminal views open (up to the concurrency limit of 4) | 150 MB |
  | Leak check: switch Workspaces 20× or open/close 20 transcripts | growth ≤ 5 MB |

  Re-measure the baseline when the minimum macOS or a major dependency changes, and update this table in
  the same change.
- Measure **physical footprint** (`phys_footprint` via `task_info`), not RSS.
- **How the tests apply the caps** (`MemoryTests`, step 22): a test host has its own baseline, so they check
  the growth over it against the cap minus the 29 MB baseline (launch ≤ 11 MB, normal use ≤ 51 MB). Launch
  and huge-transcript scenarios run in a fresh child `xctest` process (a warmed process reuses freed malloc
  pages and hides most of the cost); leak checks run in-process after a warm-up and also bound live malloc
  bytes. They drive `AppModel` without a window, so SwiftUI view state isn't included. Measured 2026-11-27
  (Debug, 150 Sessions + a 50 MB transcript): warm launch +3.0 MB, plus the 50 MB transcript +6.5 MB, leak
  checks < 0.5 MB, and a cold first launch +31 MB, almost all freed memory held in libmalloc's large cache
  (+4 MB with `MallocLargeCache=0`). Since 2026-12-28 the first launch stays in the launch
  cap too, at +8.5 MB ([ADR 0012](../decisions/0012-memory-budget.md)). M2 (step 33): the Changes view
  over 2,000 edits with every snippet highlighted settles at +31 MB (normal-use cap), and highlighting
  the same 100 snippets 20× doesn't grow. With giallo (ADR 0111, 2026-12-04) it settles at +27 MB; grammars
  load per language in use (1–8 MB each). Files panel (ADR 0112, `FilesPanelTests`, 2026-12-10, Debug, a
  committed git repo of 50,000 files in 5,520 folders): opening +0.8 MB, every folder expanded and scrolled
  through (55,539 rows) +29 MB (2026-12-23, ADR 0203: only opened folders are read; normal-use cap, the test window's own ~17 MB
  left out); 8 tabs of the largest files shown (~900 KB of TypeScript each, 780,000 highlight spans) add
  ~27–29 MB more (heap +12–13 MB: packed spans, only the shown tab's text, colours drawn from the spans), reported
  but not capped. Closing the panel returns the live heap to where it was (the footprint
  keeps freed pages malloc reuses), and further open-close rounds stay under 5 MB of heap.
- Decode transcript content for **visible** rows. Closed Sessions share a cache of at most eight metadata
  outlines with a 16 MiB estimated budget inside the app caps (ADR 0012).
- `claude` processes are **monitored, not capped**: every spawn and exit is recorded, and the debug view shows
  each process group's age and footprint.
- Enforced by XCTest performance tests using `XCTMemoryMetric`: launch, open a huge transcript, switch
  Workspaces, and spawn/kill cycles that must leave zero processes carrying the Marker.
