# Reader — Known Issues & Engineering TODOs

> **Last updated:** 2026-12-21

## Active Investigations / Backlog

### [TODO-01] Karaoke word-highlight drift on long sentences or multi-syllable words
- **Status:** **Mitigated in v0.3.0** (character-length + punctuation-pause weighted interpolation in `PlayerScreen.computeActiveKaraokeWordIndex` + constant `FontWeight` to remove horizontal jitter; regression test added to `rsi_eval_suite_test.dart`).
- **Optional future upgrade (Phase 2):** Check if future `sherpa-onnx` releases expose Kokoro's internal phoneme duration tensor for exact millisecond-level forced alignment.
