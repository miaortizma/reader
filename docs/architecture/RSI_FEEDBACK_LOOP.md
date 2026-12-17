# Reader — Autonomous RSI (Recursive Self-Improvement) Architecture

> **Last updated:** 2026-12-17  
> **Purpose:** Eliminate the human bottleneck in testing, debugging, and shipping Reader so coding agents can **implement → verify → inspect → self-fix** autonomously across code, UI layout, PDF parsing, TTS pronunciation, and live Android device runtime.

---

## 1. The Problem Today (Human-in-the-Loop Bottlenecks)

Previously, every iteration required the human to:
1. Wait 6–7 minutes for GitHub Actions to build an APK.
2. Manually open the app on the S25 Ultra, tap around, and report visual bugs (e.g., duplicate icons, missing loading text, scroll issues).
3. Manually listen to English/Spanish audio and report pronunciation bugs (e.g., skipped `"humanity's"`, kerning-split `"Y ang Dong"` / `"Y e W enjie"`, out-of-order audio mismatch).

Without automated **eyes** (UI/visual inspection), **ears** (phonemizer/audio evals), and **crash sensors** (`logcat`/overflow detection), parallel agents cannot reliably self-improve.

---

## 2. The 5-Layer RSI Feedback Loop

```mermaid
flowchart LR
    A["Agent Edits Code"] --> B["Layer 1: Static Gate\n(flutter analyze)"]
    B --> C["Layer 2: Deterministic Evals\n(PDF, TOC, Phonemizer, Playlist)"]
    C --> D["Layer 3: Headless UI Harness\n(Multi-viewport + Zero Overflow)"]
    D --> E["Layer 4: Live ADB Device Loop\n(screencap + uiautomator + logcat)"]
    E --> F{"All Gates Green?"}
    F -- "No (structured failure + screenshot)" --> A
    F -- "Yes" --> G["Layer 5: CI Release + ASR Audio Eval"]
```

### Layer 1 — Static & Contract Gate (< 25s local)
- **Command:** `flutter analyze --no-pub`
- **Catches:** Type errors, broken imports, lint issues, dead code, unused state before any runtime test executes.

### Layer 2 — Deterministic "Ear & Editor" Eval Suite (`app/test/rsi_eval_suite_test.dart`) (< 3s local)
Every bug previously caught by a human is permanently converted into a fast regression eval:
- **PDF Cleaning & Kerning Healing:** Verifies `Y ang Dong` → `Yang Dong`, `Y e W enjie` → `Ye Wenjie`, `T he` → `The`, while preserving valid standalone words (`I am`, `A book`, `Appendix B and`, Spanish `Y el`).
- **Interactive TOC Hierarchy:** Verifies multi-chapter heading detection, level nesting (`0/1/2`), page numbers, and repeated header/footer stripping.
- **Zero-Skip English & Spanish Phonemization:** Runs tricky real-world sentences (curly apostrophe possessives `humanity’s`, plurals `humanities`, acronyms `AI/PDF/GPU`, abbreviations `Dr./e.g./i.e.`, numbers `$50 / 50% / 2026`, OOV proper nouns) and asserts `ipaTokenCount >= inputWordCount` (**0% silent word drop rate**).
- **Out-of-Order Playlist Sync:** Simulates chaotic jump sequences (`[42, 3, 99, 17, 0, 41, 43, 18, 1]`) and asserts strict 1:1 ascending playlist alignment.
- **Growth Rule:** Every time a new bug is discovered (by agent or human), add a fixture to `rsi_eval_suite_test.dart` *before* fixing it so it can never regress.

### Layer 3 — Headless UI, Zero-Overflow & Visual PNG Capture (`app/test/rsi_ui_harness_test.dart`) (< 6s local, zero phone/emulator needed)
- Renders full app screens (`ReaderApp`, `OfflineStatusBar`, `LibraryScreen`, `PlayerScreen`, `SettingsScreen`, `ExpansionPacksScreen`) at multiple phone viewports:
  - **Galaxy S25 Ultra logical viewport:** `412 × 915`
  - **Compact Android viewport:** `360 × 780`
- **Exports real PNG screenshots** via `RenderRepaintBoundary.toImage()` into `build/rsi_screenshots/` (`library_s25.png`, `settings_s25.png`, `library_compact.png`, `settings_compact.png`) so agents can visually inspect layout, typography, spacing, and contrast with `read_file` **even on a 7.7 GB RAM PC with no Android device connected**.
- Fails automatically on any `RenderFlex overflowed`, layout assertion, or unhandled widget exception.
- Tests real user interactions (`tester.tap`, scrolling, menu open/close, state transitions).

### Layer 4 — Headless Android Emulator (Cloud KVM CI + Local AVD Fallback) & Live ADB Loop
Agents can interact with the real compiled Android APK **without any physical phone connected**:
1. **Cloud KVM Android API 34 Emulator (`.github/workflows/rsi-emulator.yml`):**
   - Runs on `ubuntu-latest` (16 GB RAM + KVM hardware acceleration via `reactivecircus/android-emulator-runner@v2`).
   - Builds the APK, boots a headless Pixel 7 (Android 14 / API 34) emulator, installs and launches `com.miaortizma.reader/.MainActivity`.
   - Drives real Android UI interactions (`adb shell input tap`, `uiautomator dump`, `screencap -p`), scans `adb logcat` for `FATAL EXCEPTION` / `FlutterError` / `RenderFlex overflowed`, and uploads screenshots + UI XML trees + logcat as downloadable artifacts (`rsi-emulator-artifacts`).
2. **Local Emulator / Physical Device (`scripts/rsi_gate.ps1 -Emulator` or `-Device`):**
   - On workstations with an Android AVD installed, `-Emulator` automatically boots the AVD headless (`-no-window -no-audio -gpu swiftshader_indirect`), waits for `sys.boot_completed`, and runs the same screenshot + `uiautomator` + `logcat` verification loop.
   - When the user's Galaxy S25 Ultra is connected, `-Device` runs directly on the physical phone in ~10s.

### Layer 5 — CI Continuous Gate & Future Audio Round-Trip Eval (`.github/workflows/rsi-check.yml`)
- Runs Layers 1–3 automatically on every push and PR touching `app/**`.
- **Phase 2 Audio Round-Trip Eval (CI):** Synthesize a 10-sentence benchmark corpus with real Kokoro-82M INT8 ONNX in GitHub Actions, verify non-silent WAV duration-per-character bounds (catches skipped words in actual audio!), and optionally run `faster-whisper` (`tiny`/`base`) transcription to enforce **Word Error Rate (WER) < 10%** end-to-end.

---

## 3. Agent Self-Improvement Protocol (How Parallel Agents Use RSI)

When fanning out features from `docs/product/TWO_WEEK_PLAYSTORE_PLAN.md`:
1. **Before coding:** Each worker reads the target spec and adds failing evals/widget tests for its feature (e.g., EPUB parser eval, Pronunciation Dictionary eval, Expansion Packs UI overflow check).
2. **During coding:** Worker runs `powershell -ExecutionPolicy Bypass -File scripts/rsi_gate.ps1` locally (< 30s) until `RSI_STATUS: PASSED`.
3. **Visual / Device check:** Coordinator merges work, builds/installs APK, runs `scripts/rsi_gate.ps1 -Device`, inspects the captured screenshot via `read_file`, and auto-fixes any visual or `logcat` issue before handing off to the user.

---

## 4. Files Implementing RSI in This Repo

- [rsi_eval_suite_test.dart](../../app/test/rsi_eval_suite_test.dart) — Deterministic PDF, TOC, phonemizer, and playlist sync evals.
- [rsi_ui_harness_test.dart](../../app/test/rsi_ui_harness_test.dart) — Headless multi-viewport UI & zero-overflow harness.
- [rsi_gate.ps1](../../scripts/rsi_gate.ps1) — Single-command local + local AVD emulator + live ADB screenshot/logcat gate.
- [rsi-check.yml](../../.github/workflows/rsi-check.yml) — Fast GitHub Actions static + eval + headless UI gate on every push/PR.
- [rsi-emulator.yml](../../.github/workflows/rsi-emulator.yml) — Cloud KVM Android API 34 Emulator E2E interaction, screenshot, and logcat gate.
