# AGENTS.md

Concise engineering guide for coding agents working in `miaortizma/reader`.
Read `docs/STATUS.md` at the start of every session.

## Verification Commands
- **Full local quality gate (required before every commit):**
  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts/verify.ps1
  ```
- **Visual theme preview renderer (~4s, outputs 8 PNGs to `build/theme_previews/`):**
  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts/render_theme_previews.ps1
  ```
- **Python worker unit tests:**
  ```powershell
  python -m unittest discover -s tests -v
  ```
- **Build & release signed Android APK (CI only):**
  ```powershell
  gh workflow run release-apk.yml -R miaortizma/reader -f tag=vX.Y.Z
  ```

## Environment & Hardware Constraints
- **Local Windows host has ~7.7 GB RAM:** Never run local Gradle APK builds (`flutter build apk` / `flutter run`). Run `scripts/verify.ps1` locally and build signed APKs via GitHub Actions `release-apk.yml`.
- **Git SHA-256 repository:** GitHub Actions workflows must use `git clone`, never `actions/checkout@*` (enforced by `architecture_guardrails_test.dart`).
- **SQLite in `testWidgets`:** All `sqflite_common_ffi` DB calls inside `testWidgets` must execute inside `tester.runAsync(...)` to avoid `FakeAsync` deadlocks.
- **Git author:** Keep commits authored as `miaortizma <14152078+miaortizma@users.noreply.github.com>`.

## Engineering & Spec Discipline
- **Deterministic guardrails over prose:** When fixing a recurring bug or boundary violation, encode the rule in `app/analysis_options.yaml` or `app/test/architecture_guardrails_test.dart` rather than adding prose notes here.
- **Spec-Driven Development:** Non-trivial features require a spec under `docs/specs/<NNN-feature>/spec.md` (`Specify -> Plan -> Tasks -> Implement`) before coding.
- **Architectural boundaries:** `app/lib/core/` and `app/lib/data/` must never import UI (`features/`, `material_ui`). Background synthesis (`ConversionService`) must preserve playback checkpoints via `updateBookMetadataPreservingCheckpoint`.
- **Security:** Never commit `*.jks`, `*.keystore`, `key.properties`, `scripts/run_dev.ps1`, `build/`, or `app/android/.kotlin/`.
- **Commercial Model Licensing (HARD RULE):** Before recommending, downloading, or writing code for ANY ML/TTS model or voice asset, ALWAYS verify the **pre-trained weights license** (not just the repo code license) by reading its actual HuggingFace model card / `LICENSE` file. Never recommend or integrate non-commercial (`CC-BY-NC`, `CPML`, research-only, Emilia-derived NC) weights. Every model enum must declare `weightsLicense` on the commercial allowlist (enforced by `architecture_guardrails_test.dart`).

## Versioning (SemVer)
- Current baseline is `v0.7.0` (never rewrite published tags).
- **Default to `PATCH` (`v0.7.1`, `v0.7.2`, …)** for bug fixes, UX polish, refactors, and iterations on an in-progress feature.
- **Bump `MINOR` (`v0.8.0`) ONLY** when a full feature spec (`docs/specs/<NNN>/`) ships end-to-end as a cohesive milestone (never bump minor per commit or quick follow-up).
- **Reserve `MAJOR` (`v1.0.0`)** strictly for the public Google Play Store launch.
- Avoid cutting back-to-back tags while iterating; if a newer commit supersedes an in-flight CI release build, cancel the old run (`gh run cancel`) instead of burning another version number.

## Key References
- Current release & backlog: `docs/STATUS.md`
- Architecture Decision Records: `docs/adr/`
- Active feature specs: `docs/specs/`
