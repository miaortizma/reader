# Reader — Pricing Benchmark & Monetization Strategy

> **Last updated:** 2026-12-17  
> **Positioning:** 100% offline neural AI audiobook reader (Kokoro-82M INT8 on-device) with zero server cost per listening hour, modular one-time **Expansion Packs** (Kanji Study model), and optional cloud-only add-ons.

---

## 1. Market Pricing Benchmark (2025–2026)

| App | Model | Free Tier | Paid Pricing (USD) | On-Device Neural AI | Word-Level Karaoke |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Speechify** | Subscription | 10 basic voices, max 1.5x | **\$29/mo** or **\$139/yr** | No (cloud) | Yes |
| **NaturalReader** | Subscription | Basic voices, daily cap | **\$13.90–\$25.90/mo** or **\$79–\$159/yr** | No (cloud) | Yes |
| **ElevenReader** | Subscription / Hour Packs | 10 hrs/mo AI audio | **\$11/mo** or **\$99/yr** (or 10h for \$5) | Download-only | Yes |
| **ReadEra Premium** | One-time purchase | Full offline reader (no sync) | **\$14.99 one-time** | No (Android system TTS) | Sentence only |
| **Speech Central** | One-time purchase | Daily article cap | **\$9.99–\$12.99 one-time** | External engine / BYO API | Basic |
| **Kanji Study** *(reference model)* | Modular one-time packs | Generous core app | **\$3.99–\$14.99 per pack** (or bundle) | 100% offline | N/A |

### Key Market Takeaways
1. **Severe subscription fatigue:** Cloud readers charge **\$99–\$159/year** because they pay cloud GPU inference per user-hour. Android power-users actively search for one-time alternatives.
2. **Quality gap in one-time apps:** Existing one-time apps (\$10–\$15) rely on robotic Android system TTS or require users to wire up third-party APIs/engines manually.
3. **Reader's structural cost advantage:** On-device Kokoro-82M INT8 inference costs **\$0 per hour** in servers, enabling permanent one-time packs with ~85% net margin (after Google Play's 15% indie fee on the first \$1M/year).

---

## 2. Recommended Monetization: Kanji Study–Style Expansion Packs

Instead of locking basic reading behind a subscription, Reader offers a **generous Free Core** plus **modular one-time Expansion Packs** (Google Play Billing non-consumable IAPs) and an optional **Cloud AI Pass** only for features with real server costs.

### Tier 0 — Free Core (\$0 forever, no ads)
- Unlimited offline PDF reading with **Kokoro-82M INT8** (core Spanish + English voices).
- Interactive Table of Contents (embedded bookmarks + automatic heading detection).
- Bidirectional infinite-scroll karaoke reader + tap-to-jump streaming.
- Playback speed control (`0.8x–2.0x`) + live Offline/CPU/RAM status bar.
- Optional **Tip Jar** (Google Play Billing consumables: \$2.99 / \$4.99 / \$9.99).

### Modular One-Time Expansion Packs (Buy only what you need)

| Expansion Pack | Suggested Price (US) | Localized LATAM/Emerging | Included Features (100% On-Device) |
| :--- | :--- | :--- | :--- |
| **1. Formats & Library Pack** | **\$3.99** | \$1.99 | **EPUB, DOCX, TXT, Web Articles** (share from Chrome), smart shelves & tags. |
| **2. Voices & Export Pack** | **\$4.99** | \$2.49 | All Kokoro voices + **Piper ultra-fast engine** (10–20x real-time) + **Export full `.m4b`/`.mp3` audiobooks** with chapter markers. |
| **3. Study & Reading Comfort Pack** | **\$3.99** | \$1.99 | **Pronunciation dictionary** (fix custom names/acronyms), highlights, audio bookmarks, Markdown/Notion export, **Sleep Timer**, AMOLED/Sepia themes, **OpenDyslexic** font. |
| **4. Scanned PDF OCR Pack** | **\$3.99** | \$1.99 | Offline on-device **OCR** (Google ML Kit) to convert scanned/image-only PDFs into clean audiobooks. |
| **Complete Offline Bundle** *(All 4 Packs)* | **\$9.99** *(save ~38%)* | \$4.99 | Unlocks all current local Expansion Packs forever with one purchase. |

### Optional Cloud Add-On (Only when server/GPU costs exist)

| Add-On | Price | Why Subscription Is Justified |
| :--- | :--- | :--- |
| **Reader Cloud & AI Plus** *(Phase 2)* | **\$4.99/mo** or **\$39/yr** | Multi-device cloud sync, **Spoiler-Free AI Book Chat** (RAG capped at your current paragraph), chapter recaps, and managed cloud GPU narration (multi-speaker / ultra-HD voices). |

---

## 3. Google Play Policy & Rollout Notes

1. **Google Play Billing compliance:** All in-app tips, Expansion Packs, and bundles MUST use Google Play Billing (never link to Ko-fi/Patreon inside the Play Store APK; keep GitHub Sponsors/Ko-fi on the web/README only).
2. **Play Store build flavor:** Hide the developer **Colab GPU OAuth** tab in the Play Store release flavor (`--dart-define=PLAY_STORE_BUILD=true`) to avoid Google OAuth app verification friction and Colab ToS concerns.
3. **2-Phase Rollout:**
   - **Phase 1 (Launch):** Ship Free Core + Tip Jar + first 1–2 Expansion Packs (Formats + Study/Export). Gather 1,000+ users and 4.7★+ reviews.
   - **Phase 2 (Growth):** Launch Complete Bundle + OCR Pack + optional Cloud AI Plus.
