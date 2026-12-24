# Spec 002: Side-by-Side PDF Debug Split View

## Goal
Provide a 1-tap debug toggle in `PlayerScreen` that splits the screen side-by-side:
- **Left pane:** Our infinite-scroll karaoke reader (processed text).
- **Right pane:** The rendered image of the exact source PDF page for the active batch, synced automatically as playback or user selection moves.

This lets developers and QA immediately spot PDF extraction defects (missing lines, kerning splits, stray headers/footers, column ordering bugs, or mis-ordered chapters).

## Design Decisions
1. **Zero-dependency native rendering on Android:** Use Android's built-in `android.graphics.pdf.PdfRenderer` (API 21+, our `minSdk` is 24) behind a `MethodChannel` (`com.miaortizma.reader/pdf_renderer`) + in-memory LRU cache (8 pages). Zero APK bloat.
2. **Exact per-batch page tracking:** Persist `page_number` (1-based) on `audio_batches` (DB v7) populated directly by `LocalPdfProcessor`. For legacy books with `page_number == 0`, interpolate from `tocEntries` and expose `<` / `>` manual page nudge buttons.
3. **Sync contract:** Whenever `activeBatchIndex` changes (playback advance, paragraph tap, TOC/bookmark jump), the PDF pane updates automatically to `resolvedPageNumber(activeBatch)`. Pinch-to-zoom (`InteractiveViewer` 1x–4x) allows inspecting fine print.

## Acceptance Criteria
- [ ] `LocalPdfProcessor` assigns exact 1-based `pageNumber` to every batch across multi-page chapters.
- [ ] `audio_batches.page_number` persists in SQLite (DB v7 with auto-migration).
- [ ] Native Android `MainActivity.kt` renders any PDF page to PNG bytes off the UI thread.
- [ ] Tapping the debug compare toggle (`Icons.compare_outlined`) in `PlayerScreen` opens the 50/50 side-by-side view and syncs the PDF page automatically as batches change.
- [ ] `scripts/verify.ps1` passes with 0 analyzer issues and 100% green tests.
