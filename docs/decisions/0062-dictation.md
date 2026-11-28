---
number: 0062
title: Dictation in the composer with Parakeet Ultra by default, Apple engines as options, and English-only AI tidying
status: proposed
date: 2026-11-28
decided-by: Claude (requested by @Dyqmin)
affects: [docs/architecture/dictation.md, docs/architecture/overview.md, docs/product/glossary.md, docs/product/review-notes.md]
---
## Decision

A mic button left of Send records the microphone (`AVAudioEngine`) and puts the transcript into the composer,
like Wispr Flow but on the Mac only. Nothing is sent by itself. Details: [dictation](../architecture/dictation.md).

- **Engines are a registry.** Parakeet Ultra through FluidAudio is the default; Apple Dictation
  (`DictationTranscriber`) and Apple Speech (`SpeechTranscriber`) are options in Settings, so they can be
  compared on a real voice.
- **Cleanup:** filler words go by rules in every language; Foundation Models then tidies English only, and
  its output is used only when it keeps the speaker's words.
- **New dependency:** FluidAudio 0.18.3 (exact), with `traits: []` so only speech-to-text is built (no TTS,
  diarization or prebuilt text-normalization binary). The model (595 MB) downloads from HuggingFace on the
  first click into the app's support folder.
- **Memory budget exception:** Parakeet takes about 600 MB while loaded. It loads on use and unloads after
  two quiet minutes.

## Why

- @Dyqmin asked for dictation like Wispr Flow, with SpeechAnalyzer or Parakeet v3 and Foundation Models
  cleanup, and was unsure how Apple's engine handles Polish and Polish-accented English.
- Checked on this Mac (2026-11-28): `SpeechTranscriber` has no Polish; `DictationTranscriber` does.
  Foundation Models doesn't list Polish, and given Polish dictation it translated it into English
  ("yyy no wiec chcialbym…" → "No, maybe I can fix the test…"). English came back in 0.7 s.
- FluidAudio recommends Parakeet Ultra over v3: the same model post-trained, more accurate in every
  language (FLEURS 24-language mean 11.67 vs 14.81 % WER) at the same speed. @Dyqmin chose Ultra and
  "rules + AI for English".
- Probe on `say` voices: Apple Dictation transcribed Polish in 0.35 s ("test" heard as "tekst") and
  English in 0.2 s; Parakeet Ultra got both exactly, in 1.0 and 1.5 s (Debug build). The first tidy
  prompt rewrote "can you fix X and then run Y?" into "Fix X. Run Y.", which led to the word-keeping check.

## Replaces / alternatives considered

- **SpeechTranscriber only:** no Polish.
- **Foundation Models for every language** (stricter prompt, language check): it translates Polish; rejected.
- **Live text while speaking:** Parakeet v3-family models are batch; a batch run on stop is fast enough
  (Neural Engine, faster than real time). Streaming can come later for the Apple engines.
- **Parakeet v3 or Redux:** v3 is less accurate than Ultra; Redux is smaller but worse in English.
