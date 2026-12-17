# Reader — 2-Week Plan to Google Play Store (v1.0.0)

> **Starting point:** `v0.2.9` (working offline Kokoro-82M INT8, warm Isolate streaming, interactive TOC, bidirectional infinite-scroll karaoke, live CPU/RAM bar, 24 passing unit tests, automated signed APK CI).  
> **Target:** Google Play **Closed/Open Testing & Production Submission (`v1.0.0`)** with a clean Free Core + Kanji Study–style **Expansion Packs** foundation.

---

## Week 1 — Core Product Polish & Play Store Readiness

### Day 1: Play Store Flavor & Onboarding Polish
- Add compile-time flag `--dart-define=PLAY_STORE_BUILD=true` to hide the developer Colab GPU tab and OAuth settings in Play Store builds (keeping Colab available for dev/power-user builds).
- Add a clean 2-step **First-Run Onboarding** screen: explains 100% offline privacy and lets the user pre-download Kokoro-82M (~132 MB) with a clear progress bar or skip straight to Library.
- Add an **App Icon** (adaptive Android icon) and branded splash screen.

### Day 2: Lock-Screen Media Controls & Background Playback
- Integrate `audio_service` with `AudioPlayerService` so playback continues reliably with screen off, shows a proper Android media notification (book title, chapter title, play/pause/±15s), and responds to Bluetooth headphone buttons.
- Verify Android 14/15 foreground service permissions (`FOREGROUND_SERVICE_MEDIA_PLAYBACK`) in `AndroidManifest.xml`.

### Day 3: EPUB Support (Formats Expansion Core)
- Add pure-Dart EPUB parser (`epubx` or `archive` + XML spine/NCX/NAV parser) producing the exact same `LocalPdfManifest` + `List<TocEntry>` structure as PDFs.
- Update file picker to accept both `.pdf` and `.epub`.
- Add unit tests for EPUB chapter/TOC extraction and cleaning.

### Day 4: Custom Pronunciation Dictionary + Reading Comfort
- Add a **Pronunciation Dictionary** (per-book and global `word -> spoken replacement`, persisted in SQLite) applied right before `EnglishPhonemizer` / `SpanishPhonemizer` so users can fix any name or technical term in 5 seconds.
- Add **Reader Display Controls** (font size slider `16–28sp`, line spacing, Light / Dark / Sepia / AMOLED themes) and a **Sleep Timer** (`15 / 30 / 45 / 60 min / End of chapter`).

### Day 5: Stability, Edge Cases & Device QA
- Test across long PDFs (500+ pages), EPUBs, scanned PDFs (clear friendly message), low-RAM edge cases, and interruption handling (phone calls, unplugging headphones).
- Add crash-safe recovery for interrupted downloads and corrupted `.wav` files.
- Ensure `flutter analyze` = 0 warnings and expand unit/widget test suite to 35+ tests.

---

## Week 2 — Monetization (Expansion Packs), Play Store Listing & Launch

### Day 6: Google Play Billing & Expansion Pack Architecture
- Integrate `in_app_purchase` (Google Play Billing v6+) with a clean `EntitlementService` backed by local cache + Play Store purchase restoration (`restorePurchases`).
- Define initial SKUs in Google Play Console:
  - `tip_small` (\$2.99), `tip_medium` (\$4.99), `tip_large` (\$9.99) *(Tip Jar)*
  - `pack_formats` (\$3.99 — EPUB/TXT/Web)
  - `pack_study` (\$3.99 — Pronunciation Dictionary, Sleep Timer, Themes, Bookmarks)
  - `pack_voices_export` (\$4.99 — Full voice catalog + `.m4b`/`.mp3` export)
  - `bundle_complete` (\$9.99 — All Offline Packs)

### Day 7: Storefront UI ("Expansion Packs" Screen)
- Build a clean, transparent **Expansion Packs** screen (inspired by Kanji Study):
  - Clear card per pack with "Try preview / What's included / One-time price".
  - Explicit promise banner: *"No subscriptions. Every pack is yours forever. Core offline reading stays free."*
  - Restore Purchases button + Support / Tip Jar section.

### Day 8: Audiobook Export (`.mp3` / `.m4b` Pack Feature) + Bookmarks
- Add chapter-merged audio export (`Share / Save to Downloads`) for synthesized chapters so the **Voices & Export Pack** delivers immediate tangible value on Day 1.
- Add one-tap **Audio Bookmarks** inside the karaoke reader (save paragraph + timestamp + optional note).

### Day 9: AAB Build Pipeline & Signing
- Extend `.github/workflows/release-apk.yml` (or add `release-playstore.yml`) to build a signed **Android App Bundle (`.aab`)** with `PLAY_STORE_BUILD=true`, ProGuard/R8 shrinking rules tested for `sherpa_onnx` & `syncfusion_flutter_pdf`, and proper `versionCode` auto-increment.
- Test the release `.aab` locally via `bundletool` on the S25 Ultra (verify zero missing native `.so` libs or R8 reflection crashes!).

### Day 10: Legal, Privacy & Play Console Metadata
- Publish a clear **Privacy Policy** (GitHub Pages on `miaortizma/reader`): zero user tracking, files never leave the device, model downloaded once from Hugging Face/GitHub Releases.
- Fill out Google Play **Data Safety** form (no personal data collected) and **Content Rating** questionnaire.
- Prepare Play Store assets: 6–8 high-contrast phone screenshots (Library, Interactive TOC, Infinite-Scroll Karaoke, Offline CPU/RAM Bar, Expansion Packs), feature graphic (`1024x500`), and Spanish + English store descriptions.

### Day 11–12: Google Play Closed Testing Track
- Upload `v1.0.0.aab` to the **Closed Testing** track.
- Invite 12–20 beta testers (required for personal Play Console accounts; recruit from friends + `r/AndroidClosedTesting` / `r/androidapps`).
- Monitor Play Console ANRs/crashes and fix any device-specific issues (Samsung, Pixel, Xiaomi, MediaTek/Exynos CPUs).

### Day 13: Final Polish & Pre-Launch Marketing Prep
- Ship `v1.0.1` with beta tester feedback fixes.
- Draft authentic, non-spammy launch posts for `r/androidapps`, `r/audiobooks`, and `r/LocalLLaMA` highlighting: *"100% offline Kokoro-82M PDF/EPUB audiobook reader with infinite-scroll karaoke — no \$139/yr subscription."*

### Day 14: Production Submission & Launch
- Submit `v1.0.1` to Google Play **Production** review.
- Tag `v1.0.0` release on GitHub and start tracking installs, crash-free rate (>99.5% target), and pack conversion.

---

## Post-Launch Backlog (Weeks 3–4 / v1.1)
- **Offline OCR Pack** (Google ML Kit text recognition for scanned PDFs).
- **Piper TTS Engine** alongside Kokoro (10–20x real-time bulk book generation).
- **Web Article Import** (Android share sheet from Chrome → clean article → offline karaoke).
- **Optional Reader Cloud & AI Plus** (multi-device sync + spoiler-free AI book chat).
