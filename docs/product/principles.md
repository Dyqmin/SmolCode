# UI, motion and memory principles

These rules are binding. A change to them needs an ADR.

## Attention

- Four [Attention states](glossary.md#attention-state): **needs you**, **working**, **done but not
  reviewed**, **idle**. Only "needs you" interrupts (badge, notification).
- Each state is a dot with a distinct color **and** a distinct static shape: filled (needs you), ring
  (working), half-filled (done, not reviewed), hollow (idle). Color is never the only signal. **No
  pulsing.**
- The same state text appears in the hover tooltip, in the session header, and as the accessibility label.
- A shortcut jumps to the next Session that needs you.
- Stable positions: nothing reorders while the user is looking. Re-sort only on request, or when a Session
  changes state group.
- The Cache ring around the dot updates in small steps every few seconds, never as a smooth drain. Its
  tooltip says that it's an estimate.

## Reading and resuming

- Opening a Session shows the Catch-up card ("since you last looked") first. It's built deterministically
  with no model call.
- Consecutive tool calls collapse into one step ("Read 6 files · edited 2 · ran tests ✓"). Agent prose and
  questions stay at full weight. **Errors never collapse.**
- The diff is a primary output, alongside the chat.
- Approvals are inline cards in the "needs you" flow, **never modal dialogs**. Each card shows what will run,
  which files it touches, and the agent's stated reason, next to the buttons.

## Motion

- **One spring** for everything: a theme token in physical terms (mass, stiffness, damping), derived into
  both SwiftUI `interpolatingSpring` and `CASpringAnimation`, so AppKit and SwiftUI parts settle the same way.
- **Morph, don't pop.** The Picker grows from the composer. Typed `/rev` morphs into the Chip. A collapsed
  step opens space first, then its content settles in. The transcript/terminal toggle is one surface
  changing content.
- **Motion responds, never performs.** No bouncing, shaking or pulsing to get attention.
- **Reduce Motion:** when `accessibilityDisplayShouldReduceMotion` is set, the spring token returns no
  animation. It's one switch for the whole app, tested as a first-class path.

## Native feel

- Sidebar split view, toolbar, SF Symbols, system font, the user's accent color, standard menus, focus rings.
- App shortcuts are ⌘-based. When the terminal is focused, every Ctrl/Esc key goes to the TUI.
- SwiftUI for the chrome. `NSTableView` with cell reuse (via `NSViewRepresentable`) for the transcript.
- Minimum macOS 26 (ADR 0022): Liquid Glass (`glassEffect`, `GlassEffectContainer`) for floating chrome, and `glassEffectID` for morphs.

## Memory budget

- **App process target:** about 80 MB in normal use (100+ Sessions indexed, one long transcript open), and
  about 150 MB worst case with terminal views open. First measure an empty SwiftUI window, then set the
  caps at that baseline plus a margin. (ADR 0012)
- Measure **physical footprint** (`phys_footprint` via `task_info`), not RSS.
- Memory grows with what's **visible**, not with transcript length.
- `claude` processes are **monitored, not capped**: every spawn and exit is recorded, and the debug view shows
  each process group's age and footprint.
- Enforced by XCTest performance tests using `XCTMemoryMetric`: launch, open a huge transcript, switch
  Workspaces, and spawn/kill cycles that must leave zero processes carrying the Marker.
