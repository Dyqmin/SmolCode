---
number: 0067
title: Waiting Attention dots pulse, idle has no dot, and sounds mark "needs you" and "finished"
status: proposed
date: 2026-11-28
decided-by: Claude, accepted by @Dyqmin
affects: [docs/product/principles.md, docs/product/glossary.md, docs/product/requirements.md, docs/product/visual-design.md]
---
**Changed since** (noted 2026-12-28): every dot is filled (ADR 0078), and both sounds are off until one is chosen (ADR 0069).

## Decision

Amends principles.md ("Attention", "Motion") and the Attention colors of ADR 0065.

| State | Dot | Motion |
|---|---|---|
| Needs you | filled, yellow `#FFD23F` | fast pulse: opacity 30% ↔ 100%, 1 s |
| Working | ring, gray `#8E8E93` | slow pulse: opacity 35% ↔ 100%, 2.2 s |
| Done, not reviewed | half-filled, green `#4CC38A` | still |
| Idle | none; the space is kept so titles line up | — |

- Each state keeps its own shape, so color is never the only signal (yellow and green are the pair
  red-green color blindness confuses most) and the states still read with Reduce Motion on.
- Pulses are a smooth opacity wave from one shared clock (`AttentionPulse`, a `TimelineView` at up to
  30 fps), so dots in the same state breathe together. Reduce Motion stops them: the dots are still.
- The Cache ring still shows around an idle Session, as a ring around an empty spot.
- **Sounds:** one when a Session starts needing you, one when it finishes a turn you haven't seen (enters
  "done, not reviewed"). At most one sound per second ("needs you" wins), none for the states found at
  launch, and no "needs you" sound for the Session you're looking at in the active app.
- **The app ships no sound files.** Settings › Sounds picks each event's sound: None, a macOS alert sound
  (defaults: Glass for needs you, Tink for finished), or any audio file on the Mac (stored as its path in
  the app's defaults, `sound.needsYou` / `sound.finished`; a missing file plays nothing). A speaker button
  previews it. Code: `AttentionSoundTracker` (pure, tested), `SoundChoice`, `AttentionSoundPlayer`.

## Why

@Dyqmin: an idle dot is noise; a working Session should look alive but quiet, a Session that needs you
should be the most visible thing in the sidebar, and a sound should tell you when an agent needs you or is
finished, without looking.

## Replaces / alternatives considered

- **"No pulsing" (principles.md):** reversed for the two waiting states only; motion still never bounces or
  shakes, and nothing else pulses.
- **Color only (no shapes):** fails for color blindness and under Reduce Motion.
- **Hiding the space for idle:** titles would jump sideways as states change.
- **Bundling custom sound files:** their licence wasn't cleared; users can pick their own files instead.
- **Separate animations per dot (`repeatForever`):** they drift apart and survive cell reuse badly; one
  clock keeps them in step.
