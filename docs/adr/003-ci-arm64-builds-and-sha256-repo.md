# ADR-003: CI-Built Split APKs & SHA-256 Git Workflows

- **Status:** Accepted
- **Date:** 2026-12-16

## Context
The local development machine has 7.7 GB RAM, where running Gradle + native `sherpa_onnx` packaging causes heavy disk paging and instability. Additionally, this repository uses Git's SHA-256 object format, which is unsupported by `actions/checkout@v4`.

## Decision
1. Run fast deterministic verification locally (`scripts/verify.ps1`: `flutter analyze` + headless `flutter test` + architecture guardrails).
2. Build signed `--split-per-abi` release APKs exclusively in GitHub Actions (`.github/workflows/release-apk.yml`) and deploy via `gh release download` + `adb install -r`.
3. All GitHub Actions workflows must clone using `git clone` instead of `actions/checkout@*` (enforced deterministically by `architecture_guardrails_test.dart`).

## Consequences
- Local feedback loop stays under ~30 seconds with low RAM usage.
- Release builds are reproducible, signed, and archived on GitHub Releases.
