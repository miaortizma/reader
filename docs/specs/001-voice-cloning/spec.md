# On-Device Voice Cloning Architecture (Pocket TTS)

## 1. Product Goal
Allow users to listen to PDFs in **English and Spanish** using their own voice (or custom voice profiles) **100% locally on-device**. Recorded voice samples must never leave the device.

## 2. Core Architectural Principles
1. **Zero-friction UX:** Users pick a single voice profile (e.g., *"Mi voz"*). They never manage model filenames, ONNX runtimes, or per-language technical wiring.
2. **Natural accent per language (optional multi-sample):** A single 10s sample works as a universal cross-lingual fallback, while optional per-language samples (`es`, `en`) under the same profile eliminate accent/prosody drift when reading in both languages.
3. **Single inference runtime:** Reuse `sherpa_onnx` (`OfflineTtsPocketModelConfig`), already bundled in the APK.
4. **Memory discipline:** Keep at most **one** warm TTS model loaded in the persistent synthesis `Isolate` (LRU-1 swap between Kokoro and Pocket TTS).

## 3. System Topology

```mermaid
flowchart LR
  UI["UI: Mi Voz + Reader"] --> VP["VoiceProfileRepository (SQLite)"]
  UI --> Router["TtsEngineRouter"]
  Router --> Kokoro["KokoroBackend (Standard voices)"]
  Router --> Pocket["PocketTtsBackend (Local cloning)"]
  Router --> Colab["ColabGpuBackend (Optional cloud)"]
  Pocket --> Reg["OnDeviceModelRegistry (Manifest + SHA-256)"]
  Pocket --> Iso["WarmTtsIsolate (LRU-1 active model)"]
  VP --> WAV["/app_docs/voices/*.wav (local-only, no cloud backup)"]
```

## 4. Domain & Persistence Model

### SQLite Schema (`voice_profiles` + `voice_samples`)
- `voice_profiles`:
  - `id TEXT PRIMARY KEY`
  - `name TEXT NOT NULL` (e.g. `"Mi voz"`)
  - `default_language TEXT NOT NULL DEFAULT 'es'`
  - `created_at TEXT NOT NULL`, `updated_at TEXT NOT NULL`
- `voice_samples`:
  - `id TEXT PRIMARY KEY`
  - `profile_id TEXT NOT NULL REFERENCES voice_profiles(id) ON DELETE CASCADE`
  - `language TEXT NOT NULL` (`'es'`, `'en'`, etc.; `UNIQUE(profile_id, language)`)
  - `wav_path TEXT NOT NULL` (normalized mono PCM WAV under `<app_docs>/voices/`)
  - `duration_sec REAL NOT NULL`
  - `created_at TEXT NOT NULL`

### Sample Resolution Rule
When synthesizing a book in language `L` with profile `P`:
1. Use `voice_samples(profile_id = P, language = L)` if present.
2. Otherwise fall back to `voice_samples(profile_id = P, language = P.default_language)` (or first available sample).

### Privacy Guarantee
- Exclude `/voices/` from Android Auto Backup (`android:fullBackupContent` / `dataExtractionRules`) so voice recordings are strictly local-only.
- Deleting a `VoiceProfile` deletes both its SQLite rows and all `.wav` files on disk.

## 5. Backend Abstraction & Model Registry

### `LocalTtsBackend` Interface
```dart
abstract class LocalTtsBackend {
  String get id;
  Set<String> get supportedLanguages;
  bool get supportsVoiceCloning;

  Future<void> ensureReady({void Function(String status, double? progress)? onProgress});
  Future<SynthesizedClip> synthesize({
    required String text,
    required String language,
    String? voiceId,
    String? referenceWavPath,
    double speed = 1.0,
  });
}
```

### `OnDeviceModelRegistry`
Declarative `ModelDescriptor` catalog (`id`, `backend`, `languages`, `url`, `sizeMb`, `sha256`):
- Atomic downloads (`.part` -> SHA-256 verify -> atomic rename).
- Storage management UI in Settings (view installed model sizes, delete individual packs).
- Future-proof: when a single unified EN+ES Pocket TTS bundle becomes available, only the registry manifest changes.

### Language Model Availability (Verified 2026-12)
- **English:** Official `k2-fsa/sherpa-onnx` release `sherpa-onnx-pocket-tts-int8-2026-01-26.tar.bz2` (drop-in compatible with `OfflineTtsPocketModelConfig`).
- **Spanish:** Community Hugging Face ONNX exports exist (`KevinAHM/pocket-tts-onnx`, `prasadvittaldev/pocket-tts-spanish-onnx-int4`). Before shipping Spanish cloning, verify tensor/filename compatibility (`lm_main`, `lm_flow`, `encoder`, `decoder`, `text_conditioner`, `vocab.json`, `token_scores.json`) or run `k2-fsa`'s export script once to produce a verified `sherpa-onnx` bundle.

## 6. Phased Delivery Plan
1. **Phase 1 — Foundation:** Introduce `LocalTtsBackend` + `OnDeviceModelRegistry` (migrating Kokoro onto it), add `voice_profiles` / `voice_samples` tables, and build the **Mi Voz** recorder/importer UI with 3s preview.
2. **Phase 2 — Pocket TTS Runtime:** Wire `OfflineTtsPocketModelConfig` in `WarmTtsIsolate` (caching reference audio/embedding per session) with English official pack + verified Spanish pack.
3. **Phase 3 — Production Polish:** Recording quality checks (silence/clipping/duration 6–15s), WAV normalization, Android backup exclusion rules, and end-to-end tests.
