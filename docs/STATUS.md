# Reader — Project Status

**Current Release:** `v0.8.1` (Samsung Galaxy S25 Ultra, Snapdragon 8 Elite)  
**Primary Platform:** Android (`arm64-v8a`, `minSdk 24`, offline-first Flutter)

## Shipped Capabilities (`v0.8.1`)
- **Versioned Sentence Slicing (`v2-abbrev-quotes-pagebridge`) & Surgical Per-Chapter Reprocessing:** Upgraded `LocalPdfProcessor` with abbreviation/initial/decimal protection (`Dr.`, `J. R. R.`, `Sr.`, `Fig. 2`, `3.14`), balanced quote/parenthetical preservation, fake mid-sentence paragraph-break healing, cross-page sentence bridging, and zero mid-word chops. Persisted `slicing_version` per batch in SQLite DB v9 so `PlayerScreen` detects chapters sliced by older versions and offers 1-tap **Actualizar capítulo** to re-slice & re-synthesize ONLY that chapter without touching any other chapter's audio.
- **Private On-Device Voice Cloning (`docs/specs/001-voice-cloning/spec.md`):** 100% offline, zero-cloud voice cloning for **both Spanish (`ES`) and English (`EN`)** using `sherpa_onnx 2.0.4`'s `OfflineTtsPocketModelConfig` (Pocket TTS INT8) + `haex-space/pocket-tts-sherpa-onnx` packs. Includes native Android `AudioRecord` 24kHz WAV microphone capture (`MethodChannel`), `.wav` file import, silence trimming & peak normalization, SQLite DB v8 `voice_profiles` + per-language `voice_samples` (with automatic cross-lingual fallback), `android:allowBackup="false"` privacy protection, **Mi Voz (Clonación Offline)** studio in Settings, and voice-profile pickers in Upload & Edit Book Settings.
- **PDF Tap-to-Jump, Auto Page Sync & Cross-Batch ±10s Seek:** Tapping any word/region on the rendered PDF jumps directly to that sentence (and synthesizes it if pending); automatic PDF page advancement now works seamlessly across both new and legacy pre-v0.6.0 books (automatic `page_number` backfill + TOC fallback); `-10s` / `+10s` buttons (and smart 2s resume rewind) now cross multiple short fragments seamlessly instead of clamping to a single sentence.
- **Second Automatic Bookmark (`auto_scroll`):** Automatically remembers the last paragraph you manually scrolled to (`Último scroll manual`) in the unified `bookmarks` table, pinned right below `auto_furthest` in `Índice → Marcadores` and sharing `_jumpToBookmark()`.
- **Direct PDF Karaoke Overlay & Side-by-Side Debug Split View (`docs/specs/002-pdf-debug-split-view/spec.md`):** 1-tap toggle (`Icons.compare_outlined`) opens a 50/50 split view (karaoke text | synced source PDF page via native Android `PdfRenderer`), with live word-by-word karaoke highlighting painted directly on top of the PDF via normalized `syncfusion_flutter_pdf` word bounding boxes, plus a 1-tap `Icons.open_in_full` toggle for 100% Full-Screen PDF Karaoke mode adapted to any screen size or zoom level.
- **100% Offline Local TTS:** `sherpa_onnx 2.0.4` running Kokoro-82M INT8 & Pocket TTS INT8 in persistent warm `Isolate`s (sentence-level streaming, Spanish + English hybrid phonemizers, kerning/contraction PDF text healing).
- **Interactive Navigation & Karaoke:** PDF bookmark/heading TOC parser, bidirectional infinite-scroll karaoke with `RenderBox` viewport alignment, weighted word highlighting, Portrait Focus Mode, and full-height Landscape side-rail layout.
- **Unified Bookmarks & Reading Progress:** Single `bookmarks` SQLite table (`auto_furthest`, `auto_scroll`, `manual`), `BookReadingMetrics` (chapter % + total book %), non-fullscreen chapter progress bar, `Marcadores` tab, smart 2s resume rewind, and `Estadísticas técnicas` (Stats for nerds) in Library menu.
- **App-Wide Persistent Themes:** Light, Sepia, Dark, and AMOLED persisted in SQLite (`app_prefs`) alongside font size (`16–28 pt`) and Serif/Sans-serif toggle.
- **Verification Harness:** Strict `analysis_options.yaml`, `architecture_guardrails_test.dart`, 58+ unit/widget/integration tests, reproducible 4-theme PNG preview renderer (`scripts/render_theme_previews.ps1`), and headless Android 14 emulator smoke test in CI.

## Active Backlog
1. **TTS Pronunciation & Karaoke Sync (`docs/product/KNOWN_ISSUES_AND_TODOS.md`):**
   - `[TODO-01]` Karaoke drift on long/dense paragraphs (forced alignment or shorter clause-level spans).
   - `[TODO-02]` Number-to-words normalization (EN & ES: years, decimals, ordinals, percentages, currencies).
   - `[TODO-03]` Automated Multimodal Audio QA harness (ASR round-trip WER + multimodal LLM-as-a-Judge audio listener).
2. **Play Store Readiness:** Privacy policy, Play Store listing assets, and `TWO_WEEK_PLAYSTORE_PLAN.md` milestones.
