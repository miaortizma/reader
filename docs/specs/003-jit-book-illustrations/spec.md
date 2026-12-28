# Spec 003 — JIT Spoiler-Free On-Device Book Illustrations

## Goal
Bring the feel of a classic illustrated hardcover to Reader: **rare, tasteful bookplates (min 0, max 3 per chapter)** inserted inline as special fragments right after iconic visual moments, planned once per chapter and rendered **Just-In-Time (JIT)** strictly **after** the reader passes each moment (zero spoilers).

## Core Invariants
1. **Whole-Chapter Planning (0 min, 3 max):**
   - Runs **once** when the user starts/enters a chapter (persisted in SQLite `chapter_illustrations` so it never re-plans).
   - Evaluates the **entire chapter** in one pass to pick the globally best 0–3 visual scenes with minimum spacing across the chapter's narrative arc.
   - Dry or dialogue-only chapters naturally receive **0** illustrations.
2. **Strictly Spoiler-Free & JIT:**
   - Planned slots (`status = 'planned'`) are invisible until the reader's position **passes** `batch_index` (`activeBatchIndex > batchIndex` or `furthestBatchIndex > batchIndex`).
   - Rendering only begins JIT once the reader completes that fragment, fading in smoothly as an inline bookplate below the paragraph.
3. **100% Commercial-Safe Weights & Engine:**
   - Native inference engine: `stable-diffusion.cpp` (**MIT**), Vulkan GPU accelerated on Android `arm64-v8a`.
   - Model weights allowlist: `segmind/tiny-sd` (`CreativeML OpenRAIL-M`), `SD 1.5 + LCM-LoRA` (`CreativeML OpenRAIL-M`). Enforced by `architecture_guardrails_test.dart`.
   - Cohesive bookplate art styles: **Grabado en tinta (Woodcut Etching)**, **Acuarela (Watercolor Wash)**, and **Carboncillo (Charcoal Sketch)** — adapted to Light, Sepia, Dark, and AMOLED themes.

## Architecture
- **Domain (`app/lib/core/illustrations/`):**
  - `illustration_models.dart`: `IllustrationStyle`, `IllustrationModelVariant` (with `weightsLicense`), `BookIllustrationRecord`.
  - `chapter_illustration_planner.dart`: Bilingual (EN/ES) whole-chapter visual-moment scorer, dialogue filter, spacing enforcer, and bookplate prompt builder.
- **Persistence (`app/lib/data/db/reader_database.dart`, DB v12):**
  - `chapter_illustrations` table keyed by `(book_id, batch_index)`.
- **Service (`app/lib/services/illustration_service.dart`):**
  - Orchestrates chapter-start planning, spoiler-free JIT render queue, pluggable `OnDeviceIllustrationRenderer` (`MethodChannel('com.miaortizma.reader/sd_native')`), and live update stream.
- **UI (`app/lib/features/player/player_screen.dart` & `settings_screen.dart`):**
  - Inline theme-aware Bookplate Fragment below completed illustrated paragraphs (tap-to-zoom lightbox, hide/regenerate actions) + Settings style selector & toggle.
