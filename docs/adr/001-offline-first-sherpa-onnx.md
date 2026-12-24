# ADR-001: Offline-First Local TTS via `sherpa_onnx`

- **Status:** Accepted
- **Date:** 2026-12-16

## Context
The initial MVP (`v0.1.0`) relied on Google Colab GPU runtimes via OAuth + MCP. While powerful, OAuth setup friction, transient socket drops, and Google verification requirements make a cloud-only flow unsuitable for everyday reading and Google Play Store distribution.

## Decision
Make **100% on-device offline TTS** via `sherpa_onnx >= 2.0.4` (ONNX Runtime >= 1.24.4, safe for Snapdragon 8 Elite Oryon cores) the primary engine, downloading quantized models (starting with Kokoro-82M INT8, ~132 MB) on demand to app storage. Keep Google Colab GPU as an optional advanced engine in Settings.

## Consequences
- Zero login, zero backend cost, full privacy, and instant sentence-level streaming on modern Android phones.
- APK remains small because model weights are downloaded on demand.
- Requires custom Dart phonemizers (`SpanishPhonemizer`, `EnglishPhonemizer`) since `sherpa_onnx` bundles no `espeak-ng` runtime on Android.
