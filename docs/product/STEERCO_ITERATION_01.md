# Reader — SteerCo Iteration 1 Decision Memo

**Date:** 2026-12-27  
**Baseline Product:** `v0.8.19` (93 passing tests, 0 analyzer issues, Android `arm64-v8a` signed APK)  
**Core Question:** *How do we get our very first paying client for Reader — or should we switch our strategy to maximize ROI?*

---

## 1. Executive Verdict (Chair Synthesis)

**Verdict: FREEZE ENGINEERING → RUN A 7-DAY DUAL-TRACK REVENUE SMOKE TEST (B2C Founding APK + Parallel B2B/SDK Probe).**

All 4 SteerCo panelists independently reached the same diagnosis:
1. **You have crossed into an engineering tarpit:** Between `v0.2.9` and `v0.8.19` you shipped 19+ releases for **1 user and \$0 revenue**. Not one more feature commit should be written until a stranger pays \$1.
2. **Your real moat changed:** You are no longer a generic Kokoro PDF reader competing with free Edge Read Aloud. In `v0.8.19`, your unfair advantage is **100% offline / Airplane-Mode on-device neural voice cloning (EN + ES FP32) + Direct-on-PDF Karaoke + zero \$139/yr Speechify subscription**.
3. **Do NOT wait for Google Play's 14-day closed-testing gate to validate willingness to pay.** Sell `v0.8.19` **this week** via a zero-code Gumroad / Stripe Payment Link, and test a parallel B2B privacy/SDK pitch so you have real ROI data on both paths by Day 14.

---

## 2. Panelist Summary & Key Tension

| Role | Core Call | Sharpest Insight |
| :--- | :--- | :--- |
| **Growth (`steerco-growth`)** | **Sell `v0.8.19` APK now on Gumroad (\$12 Founding Pass)** | Target APK-native, anti-subscription communities (`r/LocalLLaMA`, `r/degoogle`, `r/androidapps`, `Show HN`) + 25 Speechify-refugee DMs with a 35s **Airplane-Mode** demo video. |
| **Product (`steerco-product`)** | **Reposition around Private Offline Voice Cloning + PDF Karaoke (1 SKU: \$14.99–\$19.99)** | Ditch the 4-pack Kanji Study matrix for v1.0. Only real product refund-blocker before Play Store is **lock-screen media controls (`audio_service`)**. |
| **CFO (`steerco-finance`)** | **B2C \$3.99–\$9.99 packs = \$0.13 LTV tarpit; test B2B/SDK (\$3k–\$5k) + \$24.99 B2C anchor** | Making \$1k/mo at \$8.49 net requires ~5,900 fresh organic installs/month forever. **1 B2B offline-TTS/PDF-karaoke license deal beats 500 Play Store buyers.** |
| **Devil's Advocate (`steerco-devil`)** | **48-hour WTP smoke test before writing 1 line of code** | Sideloading an APK with mic permission + 420 MB downloads scares normal users; mid-range Androids will OOM on FP32 ("S25 Ultra illusion"). Count **credit-card checkouts only**, ignore upvotes. |

---

## 3. Explicit STOP-DOING List (Frozen Until Gate Passes)

Do **NOT** write code for any of the following until Client #1 pays:
- ❌ EPUB support (`v0.9.0`)
- ❌ 20-20-20 Eye-Care timer
- ❌ Supertonic TTS or new ONNX checkpoints
- ❌ `[TODO-01]` karaoke drift, `[TODO-02]` number-to-words, `[TODO-03]` LLM-as-a-Judge QA
- ❌ 4-tier Expansion Pack billing SKUs or Google Play Console setup

---

## 4. The 7-Day Dual-Track First-Client Playbook (\$0 Ad Spend)

### Track A — B2C Founding License Smoke Test (Days 1–7)
- **Day 1 (2 hours):**
  1. Record a **35–45s unedited screen recording** on S25 Ultra with **Airplane Mode icon clearly visible**:
     - Tap a word on a dense PDF → instant **Pocket TTS Expresivo** + **Direct PDF Karaoke** auto-flipping across a page break.
     - 8s clip of **100% offline voice cloning** (*Mi Voz* EN or ES).
  2. Create a free **Gumroad** product:
     - **Headline:** *"Turn any PDF into an audiobook in your own voice — 100% offline on Android, with live karaoke directly on the original page and zero \$139/yr subscription."*
     - **Offer:** **Founding Early Access License — \$14.99 one-time** *(normally \$24.99; includes signed `v0.8.19` `arm64-v8a` APK today, lifetime Play Store Pro unlock, 24h PDF bug-fix concierge, and 7-day no-questions refund)*.
- **Days 2–3 (Native Video Launches):**
  - Post the 35s Airplane-Mode video natively to `r/LocalLLaMA`, `r/degoogle`, and `r/androidapps` (build-in-public post, Gumroad link in top comment).
- **Days 4–5 (Pain-Point Sniper Outreach — Highest Conversion):**
  - Search Reddit & X (last 30 days) for `"Speechify alternative"`, `"ElevenReader limit"`, `"offline TTS PDF Android"`, `"ADHD PDF reader"`.
  - Send **20 targeted replies / DMs** offering the 35s demo + \$14.99 Founding License.
- **Days 6–7 (`Show HN` + Bilingual ES Push):**
  - Post `Show HN: Offline Android PDF audiobook reader with on-device voice cloning & PDF karaoke`.
  - Share the Spanish FP32 demo in 3–5 Spanish law/med/grad/dev communities (zero offline neural ES competitors).

### Track B — Parallel B2B / Privacy-SDK ROI Probe (Days 3–7, 1 hour/day)
- Send **15 cold LinkedIn/email messages** to founders/CTOs of EdTech apps, accessibility tools, indie e-readers, or legal-tech teams:
  - *"I built a production Flutter + `sherpa-onnx` engine that runs 100% offline neural voice cloning (EN/ES) + direct word-level PDF karaoke on Android with zero cloud GPU cost. Are you exploring offline audio/accessibility for your app? Happy to share a 30s demo or discuss licensing the module."*

---

## 5. Quantitative Go / Pivot / Kill Gate (Day 14 — Feeds SteerCo Iteration 2)

| Outcome by Day 14 | Trigger Metric (Real Dollars / Commitments Only) | Next Action |
| :--- | :--- | :--- |
| **DOUBLE DOWN (B2B/SDK)** | **≥1 paid pilot or LOI (≥\$1,500)** | Pivot Reader into a B2B/developer offline-TTS + PDF-karaoke SDK / white-label licensing business. |
| **DOUBLE DOWN (B2C Pro)** | **≥5–10 paid Founding Licenses (≥\$75–\$150) & ≥3% checkout conv.** | Unfreeze engineering for a **1-week Play Store sprint ONLY**: lock-screen media controls (`audio_service`), 1-SKU Play Billing (\$19.99), `[TODO-02]` numbers, ship `v1.0.0`. |
| **REPOSITION / NICHE PIVOT** | **1–4 sales clustered in 1 specific niche** (e.g., grad-school PDFs, ADHD, or parents narrating kids' books) | Narrow landing page, pricing (\$19–\$29), and roadmap exclusively to that niche; re-test 7 days. |
| **KILL / OPEN-SOURCE** | **0 paid checkouts after 300+ targeted visits + 0 B2B calls** | Stop chasing commercial revenue on Reader; open-source the repo as a flagship AI/mobile engineering portfolio piece and move to a higher-ROI opportunity. |

---

## 6. Iteration 1.5 Addendum — AI-Native Solopreneur Rebuttal (`steerco-solopreneur`)

**Correction to "Freeze All Code":** With AI coding agents, refusing to write *any* code is dinosaur thinking. The real line is **Product-Tarpit Code** (EPUB, 20-20-20, Supertonic, `[TODO-01..03]` — keep **FROZEN**) vs. **Distribution & Revenue Code** (tiny 4–6h agent-built artifacts that remove trust friction and let the product sell while you sleep):

1. **High-Trust Landing Page + Interactive Audio Proof (~4h, Cloudflare Pages):** 35s Airplane-Mode video, clickable EN/ES FP32 & cloned-voice audio samples, SHA-256/VirusTotal trust badge, **Free APK** download, **\$14.99 Lifetime Key** checkout (Gumroad/LemonSqueezy), B2B SDK inquiry CTA, and 3 comparison SEO pages (`/vs-speechify`, `/offline-pdf-reader-es`, `/offline-voice-cloning-android`).
2. **Freemium APK + Offline License-Key Unlock (~6h in Flutter):** Distribute the signed APK **free** (passes Reddit/HN moderation + lets users verify RAM/speed on their phone first; Kokoro + 1-page Pocket/Voice-Cloning preview). Pasting a Gumroad/LemonSqueezy key in Settings verifies once, caches in SQLite, and unlocks unlimited offline Pro forever.
3. **1-Tap "Share Offline Voice Clip" Viral Loop (~4h in Flutter):** Export a 12s audio clip/card from *Estudio de Voz* stamped *"Generated 100% offline in my own voice"* so every WhatsApp/X/Reddit share drives free installs.

**Updated 14-Day Plan:** Days 1–2 = ship Builds #1–#3 (`v0.8.20`) with agents (zero feature creep) → Days 3–7 = launch Free APK + Landing Page across Reddit, `Show HN`, ES communities, 20 Speechify-refugee replies, and 15 B2B SDK emails → Days 8–14 = evaluate against the exact same Day-14 dollar Go/Pivot/Kill gate.

