# Reader — Known Issues & Engineering TODOs

> **Last updated:** 2026-12-24

## Active Investigations / Backlog

### [TODO-01] Karaoke word-highlight drift on long / word-dense paragraphs
- **Observed (v0.5.0):** Even with the v0.3.0 character-length + punctuation-pause heuristic (`PlayerScreen.computeActiveKaraokeWordIndex`), long paragraphs with many words still noticeably drift out of sync by the end of the paragraph.
- **Root cause:** Linear/weighted interpolation over a single long chunk cannot track natural speech-rate variations, pauses, or multi-syllable pacing.
- **Next steps:**
  1. Investigate exposing Kokoro/Pocket internal phoneme duration tensors from `sherpa-onnx` for true millisecond-level forced alignment, OR run lightweight on-device CTC/ASR word-timestamp alignment.
  2. As an immediate fallback, cap per-chunk timing spans to short clauses (<= 10–12 words) so cumulative drift resets frequently.

### [TODO-02] Number phonemization (English & Spanish)
- **Observed (v0.5.0):** Numbers are not consistently normalized/phonemized in `EnglishPhonemizer` and `SpanishPhonemizer` (e.g. years like `1967`, large integers, decimals, percentages, ordinals `1st`/`1.º`, Roman numerals, currencies).
- **Next steps:** Add a dedicated, unit-tested `NumberToWordsNormalizer` (EN + ES) in the text preprocessing pipeline before phonemization, covering cardinals, years, decimals, percentages, ordinals, and currencies.

### [TODO-03] Automated Multimodal Audio QA ("Audio Eval Harness")
- **Goal:** Eliminate blind spots in TTS pronunciation & pacing without relying on manual listening for every change.
- **Best-fit architecture (2-tier automated eval):**
  1. **Deterministic ASR Round-Trip Check (fast, CI-friendly):** Synthesize a curated golden corpus (numbers, years, acronyms, contractions, bilingual names, long paragraphs) to `.wav`, transcribe with Whisper / `sherpa-onnx` ASR, and fail if Word Error Rate (WER) or skipped-word count exceeds threshold.
  2. **Multimodal LLM-as-a-Judge Audio Eval (deep quality gate):** Feed the synthesized `.wav` + reference text to a strong audio-capable multimodal model (e.g. Gemini) using a structured rubric to flag mispronunciations, unnatural prosody, clipped syllables, accent drift, and pacing anomalies.
- **Where it fits:** Under `docs/specs/002-audio-eval-harness/` + `scripts/eval_audio.py` (runnable locally or in CI on phonemizer/TTS changes).
