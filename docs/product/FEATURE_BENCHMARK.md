# Reader — Competitor Feature Benchmark

> **Last updated:** 2026-12-17  
> **Goal:** Compare **Reader** (current `v0.2.9` + near-term `v1.0.0` roadmap) against the leading Android PDF/eBook TTS readers to identify clear product moats and must-have gaps before Play Store launch.

---

## 1. Feature Comparison Matrix

Legend: ✅ Supported | 🟡 Partial / Paid-only / Workaround | ❌ Not supported | 🔜 Planned in 2-week plan

| Feature | **Reader (v0.2.9)** | **Reader (v1.0 Target)** | **Speechify** | **ElevenReader** | **NaturalReader** | **Speech Central** | **ReadEra** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Built-in Neural AI Voices Offline** | ✅ (Kokoro-82M) | ✅ (Kokoro + Piper) | ❌ | ❌ | ❌ | ❌ *(external)* | ❌ *(system TTS)* |
| **Zero Listening Hour Caps (Free)** | ✅ | ✅ | ❌ *(basic voices only)* | ❌ *(10h/mo)* | ❌ *(daily cap)* | ❌ *(article cap)* | ✅ *(system TTS)* |
| **100% Private (Files Stay On Device)** | ✅ | ✅ | ❌ | ❌ | ❌ | ✅ | ✅ |
| **Smart PDF Cleaning (Headers/Footers/Kerning)** | ✅ | ✅ | ✅ | ✅ | 🟡 | ✅ | 🟡 |
| **Auto Interactive Table of Contents** | ✅ *(bookmarks + font/regex)* | ✅ | 🟡 | 🟡 | 🟡 | 🟡 | ✅ *(bookmarks)* |
| **Word-Level Karaoke Highlighting** | ✅ | ✅ | ✅ | ✅ | ✅ | 🟡 *(sentence)* | 🟡 *(sentence)* |
| **Bidirectional Infinite-Scroll Reader** | ✅ | ✅ | ✅ | ✅ | 🟡 | 🟡 | ✅ |
| **Tap Any Paragraph to Stream-Generate** | ✅ *(~2–3s warm)* | ✅ | ✅ *(cloud)* | ✅ *(cloud)* | ✅ *(cloud)* | 🟡 | 🟡 |
| **Custom Pronunciation Dictionary** | ❌ | 🔜 *(Pack)* | ✅ | ❌ | ✅ | ✅ | ❌ |
| **EPUB / DOCX / TXT Support** | ❌ *(PDF only)* | 🔜 *(EPUB+TXT)* | ✅ | ✅ | ✅ | ✅ | ✅ |
| **Scanned PDF OCR (Offline)** | ❌ | 🔜 *(OCR Pack)* | ✅ *(cloud)* | ❌ | ✅ *(cloud)* | ❌ | ❌ |
| **Export Full Audiobook (`.m4b` / `.mp3`)** | ❌ | 🔜 *(Pack)* | ❌ | ❌ | 🟡 *(paid)* | ❌ | ❌ |
| **Background Audio / Lock-Screen Media Controls** | 🟡 *(audio focus)* | 🔜 *(full notification)* | ✅ | ✅ | ✅ | ✅ | ✅ |
| **Sleep Timer & Reading Themes (Sepia/AMOLED)** | ❌ | 🔜 *(Pack)* | ✅ | ✅ | ✅ | ✅ | ✅ |
| **Live Device CPU / RAM / Offline Status Bar** | ✅ | ✅ | ❌ | ❌ | ❌ | ❌ | ❌ |
| **One-Time Pricing (No Forced Subscription)** | ✅ | ✅ *(Expansion Packs)* | ❌ | ❌ | ❌ | ✅ | ✅ |

---

## 2. Reader's Core Moat (What Nobody Else Does Well)

1. **Zero-setup offline neural voices:** Unlike Speech Central or ReadEra (which force users to install external TTS bridges or settle for robotic voices), Reader ships Kokoro-82M INT8 on-demand inside one cohesive app.
2. **Real PDF surgical cleaning:** Automatic repeated header/footer stripping, de-hyphenation, kerning-split capital healing (`Y ang` → `Yang`, `Y e W enjie` → `Ye Wenjie`), and hybrid English/Spanish phonemization without `espeak-ng` word skipping.
3. **Instant jump-to-section streaming:** Warm persistent ONNX worker Isolate + sentence-level streaming + bidirectional infinite-scroll karaoke means users jump straight to Chapter 14 and start reading/listening in ~2–3 seconds instead of waiting 30 minutes to convert the whole book.
4. **Honest indie business model:** No \$139/year subscription lock-in; modular Kanji Study–style one-time Expansion Packs.

---

## 3. Critical Gaps to Close Before Play Store v1.0

| Priority | Gap | Why It Matters for Play Store Reviews |
| :---: | :--- | :--- |
| **P0** | **Android Media Notification & Lock-Screen Controls** (`audio_service`) | Users expect play/pause/skip from lock screen, Bluetooth earbuds, and notification shade. |
| **P0** | **EPUB Support** | Half of eBook readers use `.epub` (cleaner than PDF, instant chapters, huge audience). |
| **P0** | **Play Store Flavor (Hide Colab OAuth)** | Guarantees fast Play Store approval without Google OAuth verification or Colab ToS risk. |
| **P1** | **Pronunciation Dictionary** | Eliminates the #1 complaint on sci-fi/fantasy/technical books (character names & jargon). |
| **P1** | **Sleep Timer + Reading Themes / Font Size** | Table-stakes expectation for bedtime audiobook listeners. |
| **P1** | **Google Play Billing (Tip Jar + Expansion Packs)** | Enables monetization from Day 1 in full compliance with Google Play policies. |
| **P2** | **Audiobook Export (`.m4b`/`.mp3`) & Offline OCR** | High-value Expansion Pack differentiators for v1.1+. |
