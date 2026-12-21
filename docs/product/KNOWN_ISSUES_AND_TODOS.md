# Reader — Known Issues & Engineering TODOs

> **Last updated:** 2026-12-21

## Active Investigations / Backlog

### [TODO-01] Karaoke word-highlight drift on long sentences or multi-syllable words
- **Symptom:** On long text fragments or sentences with many long/multi-syllable words (e.g., technical terms, compound words, or punctuation pauses like `,`, `;`, `—`), the highlighted karaoke word drifts ahead of or behind the spoken audio.
- **Root cause hypothesis:** In `app/lib/features/player/player_screen.dart` (`_buildHighlightedWords`), the active word index is currently interpolated **uniformly by word count**:
  ```dart
  final activeWordIdx = (fraction * words.length).floor();
  ```
  This assumes every word takes the exact same duration (so `"a"` gets the same time slice as `"electroencephalography"` and commas/dashes get 0 pause weight).
- **Proposed fixes to investigate:**
  1. **Character/syllable + punctuation weighted timing (quick win):** Allocate each word's time weight proportional to `phoneme/character length + trailing punctuation pause` (e.g., `,` +3 chars, `;` +4, `.!?` +6, `—` +5) instead of uniform `1/N`.
  2. **Phoneme-level / duration-head timestamps from Kokoro ONNX (exact alignment):** Check if `sherpa-onnx` exposes Kokoro's internal phoneme duration tensor or forced alignment timestamps so each word maps to exact millisecond boundaries.
- **Verification:** Add a deterministic eval in `app/test/rsi_eval_suite_test.dart` comparing weighted vs uniform word timing on sentences mixing 1-letter words, 14-letter words, and comma/dash pauses.
