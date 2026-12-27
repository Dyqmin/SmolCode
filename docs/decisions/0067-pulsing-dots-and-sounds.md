---
number: 0067
title: Every Attention dot is filled, waiting ones pulse and idle has none; sounds for "needs you" and "finished" are off until chosen
status: accepted
date: 2026-11-28
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/principles.md, docs/product/glossary.md, docs/product/requirements.md, docs/product/visual-design.md]
---
**Changed since** (noted 2026-12-28): the pulse is drawn by Core Animation, not a `TimelineView` (ADR 0146), and the colors come from the theme's palette (ADRs 0097, 0098).

## Decision

Amends principles.md ("Attention", "Motion") and the Attention colors of ADR 0065.

| State | Dot | Motion |
|---|---|---|
| Needs you | filled, yellow `#FFD23F` | fast pulse: opacity 30% ↔ 100%, 1 s |
| Working | filled, gray `#8E8E93` | slow pulse: opacity 35% ↔ 100%, 2.2 s |
| Done, not reviewed | filled, green `#4CC38A` | still |
| Idle | none; the space is kept so titles line up | — |

- **One shape** (2026-11-30, was ADR 0078; first "working" was a ring and "done" half-filled): states differ by color and motion only. With Reduce
  Motion on, "needs you" (yellow) and "done" (green) differ by color alone, the pair red-green color blindness confuses most. The tooltip, the
  Session header's text and the accessibility label still name the state.
- Pulses are a smooth opacity wave from one shared clock (`AttentionPulse`, a `TimelineView` at up to
  30 fps), so dots in the same state breathe together. Reduce Motion stops them: the dots are still.
- The Cache ring still shows around an idle Session, as a ring around an empty spot. It uses even sizes (16 pt around an 8 pt dot) and keeps its
  stroke inside its frame, so the dot is centered on 1x displays too.
- **Sounds:** one when a Session starts needing you, one when it finishes a turn you haven't seen (enters
  "done, not reviewed"). At most one sound per second ("needs you" wins), none for the states found at
  launch, and no "needs you" sound for the Session you're looking at in the active app.
- **The app ships no sound files.** Settings › Sounds picks each event's sound: None (the default for both), a macOS
  alert sound, or any audio file on the Mac (stored as its path in
  the app's defaults, `sound.needsYou` / `sound.finished`; a missing file plays nothing). A speaker button
  previews it. Code: `AttentionSoundTracker` (pure, tested), `SoundChoice`, `AttentionSoundPlayer`.
- **Off until chosen, and only for Sessions the app runs** (2026-11-29, was ADR 0069; first Glass and Tink were on, for every watched Session): a
  headless runtime or the embedded terminal, not a `claude` in another terminal that the app only watches through its JSONL.

## Why

@Dyqmin: an idle dot is noise; a working Session should look alive but quiet, a Session that needs you
should be the most visible thing in the sidebar, and a sound should tell you when an agent needs you or is
finished, without looking.

The half-filled "done" dot read as a glitch or a half-done progress mark next to a filled one; the dots should be consistent (@Dyqmin). They also heard
the macOS "not allowed" sound now and then while the app was in the background. The likely cause: Tink played whenever any watched Session
finished a turn, and a short system tick from a background app reads as an error alert.

## Replaces / alternatives considered

- **"No pulsing" (principles.md):** reversed for the two waiting states only; motion still never bounces or
  shakes, and nothing else pulses.
- **A distinct shape per state** (built first): the ring and the half-filled dot looked inconsistent, and the half fill didn't read as "done".
- **Hiding the space for idle:** titles would jump sideways as states change.
- **Bundling custom sound files:** their licence wasn't cleared; users can pick their own files instead.
- **Separate animations per dot (`repeatForever`):** they drift apart and survive cell reuse badly; one
  clock keeps them in step.
- **A green checkmark for "done":** a shape that means finished, but not a dot; rejected for consistency.
- **A smaller filled dot for "done":** size is a weak signal in a 16 pt spot.
- **Default sounds, with a more distinct system sound:** still a sound nobody chose, from an app in the
  background.
- **Sounds for every watched Session:** the user is already watching a Session that runs in their terminal;
  a second signal from another app is noise.
