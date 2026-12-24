# Notas de Integración para el Agente Flutter (Hallazgos de Pruebas en Vivo en Colab)

Este archivo registra cambios exactos detectados al probar **en vivo** contra `https://colaboratory.googleapis.com/mcp` y una **GPU T4 real de Colab (`Python 3.13.18`, `Torch 2.14.1+cu130`)**, para que el agente de Flutter los aplique en `app/lib/` sin conflictos de merge.

---

## 1. CRÍTICO — `eligible: false` se omite en `list_runtime_specs` (Proto3)

**Archivo:** `app/lib/core/colab/colab_models.dart` (`RuntimeSpec.fromJson`)

**Problema real observado en vivo:**
Google usa JSON de Proto3 y **omite el campo `"eligible"` cuando es `false`**. En una cuenta Colab Free, `list_runtime_specs` devuelve:
```json
{ "key": { "variant": "VARIANT_GPU", "accelerator": "L4", "shape": "SHAPE_STANDARD" } },
{ "eligible": true, "key": { "variant": "VARIANT_GPU", "accelerator": "T4", "shape": "SHAPE_STANDARD" } }
```
Actualmente `RuntimeSpec.fromJson` hace `json['eligible'] as bool? ?? true`, lo que marca falsamente `L4`, `A100`, `G4` y `H100` como elegibles en Free y provoca intentos fallidos innecesarios antes de llegar a `T4`.

**Fix exacto (3 líneas):**
```dart
  factory RuntimeSpec.fromJson(Map<String, dynamic> json) {
    final isSpecEntry = json['key'] is Map<String, dynamic>;
    final spec = isSpecEntry
        ? json['key'] as Map<String, dynamic>
        : (json['runtimeSpec'] is Map<String, dynamic>
              ? json['runtimeSpec'] as Map<String, dynamic>
              : json);
    return RuntimeSpec(
      variant: spec['variant'] as String? ?? 'VARIANT_UNSPECIFIED',
      accelerator: spec['accelerator'] as String? ?? 'NONE',
      shape: spec['shape'] as String? ?? 'SHAPE_STANDARD',
      eligible: isSpecEntry
          ? (json['eligible'] as bool? ?? false)
          : (json['eligible'] as bool? ?? true),
    );
  }
```

---

## 2. UTF-8 en respuestas SSE (`text/event-stream`)

**Archivo:** `app/lib/core/colab/mcp_client.dart` (`ColabMcpClient._sendRpc`)

**Problema real observado en vivo:**
Cuando Colab responde `Content-Type: text/event-stream` sin `charset=utf-8` explícito, `response.body` en `package:http` decodifica como Latin-1 (`síntesis` → `sÃ­ntesis`), corrompiendo títulos de capítulos y previews en español.

**Fix exacto:**
Usar `final bodyText = utf8.decode(response.bodyBytes, allowMalformed: true);` en lugar de `response.body` antes de parsear SSE o JSON.

---

## 3. Compatibilidad Python 3.13 en Colab (`TtsEngineOption.pipPackages`)

**Archivos:** `app/lib/data/models/book_models.dart` y `app/lib/services/conversion_service.dart`

* **Verificado 100% en vivo en Colab T4 (`Python 3.13.18`, `Torch 2.14.1+cu130`):**
  * **`qwen3` (`pymupdf` + `qwen-tts` + `soundfile`):** ✅ Probado en vivo end-to-end (`8.51s`, `51.5 KB`, `ogg/opus` 48 kHz verificado con `ffprobe`).
  * **`kokoro` (`pymupdf` + `kokoro-onnx` + `soundfile`):** ✅ Probado en vivo end-to-end en **46s totales** (`5.51s`, `34.2 KB`, `ogg/opus` 48 kHz verificado con `ffprobe`). Ya migré `KokoroEngine` en `app/assets/colab_worker/tts_runner.py` a `kokoro-onnx`.
  * **`kokoro>=0.9.4` (anterior):** ❌ **FALLA** en `pip install` en Colab Python 3.13 (`Requires-Python >=3.10,<3.13`).
  * `ffmpeg` ya viene preinstalado en Colab (`/usr/bin/ffmpeg`); `espeak-ng` NO viene preinstalado (ya se instala automáticamente en `_runBootstrap` cuando se elige `kokoro`).

**Fix exacto en `app/lib/data/models/book_models.dart`:**
Cambiar `TtsEngineOption.kokoro.pipPackages` de:
```dart
pipPackages: ['kokoro>=0.9.4', 'soundfile'],
```
a:
```dart
pipPackages: ['kokoro-onnx', 'soundfile'],
```
