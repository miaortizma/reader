# Reader — Project Status

**Current Release:** `v0.7.1` (Samsung Galaxy S25 Ultra, Snapdragon 8 Elite)  
**Primary Platform:** Android (`arm64-v8a`, `minSdk 24`, offline-first Flutter)

## Shipped Capabilities (`v0.7.1`)
- **Second Automatic Bookmark (`auto_scroll`):** Automatically remembers the last paragraph you manually scrolled to (`Último scroll manual`) in the unified `bookmarks` table, pinned right below `auto_furthest` in `Índice → Marcadores` and sharing `_jumpToBookmark()`.
- **Direct PDF Karaoke Overlay & Side-by-Side Debug Split View (`docs/specs/002-pdf-debug-split-view/spec.md`):** 1-tap toggle (`Icons.compare_outlined`) opens a 50/50 split view (karaoke text | synced source PDF page via native Android `PdfRenderer`), with live word-by-word karaoke highlighting painted directly on top of the PDF via normalized `syncfusion_flutter_pdf` word bounding boxes, plus a 1-tap `Icons.open_in_full` toggle for 100% Full-Screen PDF Karaoke mode adapted to any screen size or zoom level.
- **100% Offline Local TTS:** `sherpa_onnx 2.0.4` running Kokoro-82M INT8 in a persistent warm `Isolate` (sentence-level streaming, Spanish + English hybrid phonemizers, kerning/contraction PDF text healing).
- **Interactive Navigation & Karaoke:** PDF bookmark/heading TOC parser, bidirectional infinite-scroll karaoke with `RenderBox` viewport alignment, weighted word highlighting, Portrait Focus Mode, and full-height Landscape side-rail layout.
- **Unified Bookmarks & Reading Progress:** Single `bookmarks` SQLite table (`auto_furthest` + `manual`), `BookReadingMetrics` (chapter % + total book %), non-fullscreen chapter progress bar, `Marcadores` tab, smart 2s resume rewind, and `Estadísticas técnicas` (Stats for nerds) in Library menu.
- **App-Wide Persistent Themes:** Light, Sepia, Dark, and AMOLED persisted in SQLite (`app_prefs`) alongside font size (`16–28 pt`) and Serif/Sans-serif toggle.
- **Verification Harness:** Strict `analysis_options.yaml`, `architecture_guardrails_test.dart`, 44+ unit/widget/integration tests, reproducible 4-theme PNG preview renderer (`scripts/render_theme_previews.ps1`), and headless Android 14 emulator smoke test in CI.

## Active Backlog
1. **Spec `001-voice-cloning`** (`docs/specs/001-voice-cloning/spec.md`): On-device voice cloning via Pocket TTS (`OfflineTtsPocketModelConfig`), `voice_profiles` + per-language `voice_samples`, and `OnDeviceModelRegistry`. Next step: verify Spanish ONNX bundle compatibility with `sherpa_onnx`.
2. **TTS Pronunciation & Karaoke Sync (`docs/product/KNOWN_ISSUES_AND_TODOS.md`):**
   - `[TODO-01]` Karaoke drift on long/dense paragraphs (forced alignment or shorter clause-level spans).
   - `[TODO-02]` Number-to-words normalization (EN & ES: years, decimals, ordinals, percentages, currencies).
   - `[TODO-03]` Automated Multimodal Audio QA harness (ASR round-trip WER + multimodal LLM-as-a-Judge audio listener).
3. **Play Store Readiness:** Privacy policy, Play Store listing assets, and `TWO_WEEK_PLAYSTORE_PLAN.md` milestones.
