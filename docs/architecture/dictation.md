# Dictation

Module: `Dictation`, with the mic button, `DictationModel` and Settings in `AppUI`. ADR:
[0062](../decisions/0062-dictation.md).

## Flow

```
mic button ─► AudioRecorder (AVAudioEngine tap → 16 kHz mono Float32, in memory)
          ─► DictationEngine.transcribe (one finished utterance, batch)
          ─► TextCleanup (filler rules; Foundation Models for English only)
          ─► AppModel.composerInsert ─► the composer's text (never sent by itself)
```

- **The button** sits left of Send. Click starts, click stops; holding it longer than half a second and
  letting go also stops (push-to-talk). Under a third of a second of audio is ignored. While recording it
  shows the input level; then a spinner while transcribing.
- **The microphone** runs only between start and stop. Audio stays in memory and is dropped after
  transcribing; nothing is written to disk.
- **Settings ▸ Dictation**: engine, language (Apple engines only), and "Tidy English with Apple
  Intelligence". Keys `dictationEngine`, `dictationLanguage`, `dictationTidyEnglish` in the app's defaults.

## Engines (a registry: `DictationEngineID`)

| Engine | Languages | Notes |
|---|---|---|
| `parakeet` (default) | 25 European incl. Polish, detected | Parakeet Ultra through FluidAudio 0.18.3 (`traits: []`: ASR only). 595 MB from HuggingFace on first click, into `<support>/Models/`. Punctuation and capitals built in. Transcribed with a Latin-script hint so Polish doesn't get Cyrillic tokens (FluidAudio #512). Unloaded after 2 quiet minutes (about 600 MB while loaded, far over the memory budget). |
| `appleDictation` | Polish or English (chosen) | `DictationTranscriber` through `SpeechAnalyzer`, punctuation on, no volatile results. macOS installs the language asset (`AssetInventory`). |
| `appleSpeech` | English (no Polish) | `SpeechTranscriber`, Apple's newer model. |

`SpeechTranscriber.supportedLocales` on macOS 26 (checked 2026-11-28): bn, de, en, es, fr, gu, hi, it, ja,
kn, ko, ks, mai, ml, mr, ne, or, pa, pt, ta, te, ur, yue, zh. No Polish. `DictationTranscriber` has Polish.

With volatile results on, a batch run's last stretch arrived only as a volatile result and no final one, so
both Apple engines run with `reportingOptions: []`.

## Cleanup (`TextCleanup`)

1. **Rules, every language:** hesitation words (um, uh, erm, yyy, eee, hmm…) are removed with the comma
   around them; the first letter is capitalized.
2. **Foundation Models, English only:** when on, Apple Intelligence is available, and `NLLanguageRecognizer`
   says English (> 0.6). A strict "fix punctuation, don't rephrase" prompt. The result is kept only if it
   adds almost no words (≤ 10 %), keeps ≥ 80 % of them and is still English (`keepsTheWords`); otherwise the
   rule-cleaned text is used. Foundation Models' languages (2026-11-28) don't include Polish; given Polish
   dictation it answered in English, so Polish never reaches it.

## Probes

`Tests/DictationTests/EngineProbeTests.swift` runs real engines on speech made by `say` (no microphone).
They're off by default: `DICTATION_PROBE=1` for the Apple engines, plus `DICTATION_PARAKEET=1` for Parakeet
(`DICTATION_MODELS=<folder>` reuses a downloaded model).

Results on 2026-11-28 (M-series Mac, Debug build, `say` voices Zosia and Samantha, 4–5 s sentences):

| Engine | Polish | English | Notes |
|---|---|---|---|
| Apple Dictation | 0.35 s, "test" heard as "tekst" | 0.2 s, "um" heard as "I'm" | |
| Parakeet Ultra | 1.0 s, exact | 1.5 s, exact ("Um" kept, then removed by the rules) | First download 612 MB (46 s); a cached load 0.2 s |
