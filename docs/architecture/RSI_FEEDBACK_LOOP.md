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

### Layer 3 — Headless UI & Zero-Overflow Harness (`app/test/rsi_ui_harness_test.dart`) (< 4s local)
- Renders full app screens (`ReaderApp`, `OfflineStatusBar`, `LibraryScreen`, `PlayerScreen`, `SettingsScreen`, `ExpansionPacksScreen`) at multiple phone viewports:
  - **Galaxy S25 Ultra logical viewport:** `412 × 915`
  - **Compact Android viewport:** `360 × 780`
- Hooks `FlutterError.onError` and **fails automatically** on any `RenderFlex overflowed`, layout assertion, or unhandled widget exception.
- Tests real user interactions (`tester.tap`, scrolling, menu open/close, state transitions).

### Layer 4 — Live Android Device Vision & Crash Loop (`scripts/rsi_gate.ps1 -Device`) (~10s when S25 Ultra is connected)
When a real Android device (or emulator) is attached via ADB, agents gain **direct eyes and telemetry**:
1. Clears `logcat` (`adb logcat -c`) and launches `com.miaortizma.reader/.MainActivity`.
2. Captures a live PNG screenshot (`adb exec-out screencap -p`) saved to `build/rsi_screenshots/` — agents inspect the PNG directly via `read_file` to verify visual hierarchy, contrast, spacing, and icons.
3. Dumps the live Android accessibility/view tree (`adb shell uiautomator dump`) so agents can verify exact widget bounds, labels, and tap targets (and optionally drive taps with `adb shell input tap x y`).
4. Scans `adb logcat -d` for `FATAL EXCEPTION`, `FlutterError`, `RenderFlex overflowed`, or `Unhandled Exception` and fails the gate immediately if any appear.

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
- [rsi_gate.ps1](../../scripts/rsi_gate.ps1) — Single-command local + live ADB screenshot/logcat gate.
- [rsi-check.yml](../../.github/workflows/rsi-check.yml) — Automated GitHub Actions RSI gate on every push/PR.
