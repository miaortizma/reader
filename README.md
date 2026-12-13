# Reader — PDF a Audiolibro con GPUs de Google Colab (MCP)

Aplicación **Flutter para Android (APK directo, sin Play Store)** que convierte PDFs en audiolibros offline utilizando las GPUs de tu propia cuenta de Google Colab a través del **Google Colab MCP Endpoint** (`https://colaboratory.googleapis.com/mcp`) y su API HTTP de transferencia (`ConnectionInfo`).

## Arquitectura (Zero-Backend)
* **Cliente Flutter (Android `minSdk 24+`):** Orquesta el ciclo de vida de la GPU vía JSON-RPC/SSE contra `colaboratory.googleapis.com/mcp`, sube el PDF en chunks de 6 MB vía `ConnectionInfo` (`PUT /api/contents/content/...`), descarga cada lote `.ogg` (Opus) apenas está listo y lo reproduce offline con `just_audio` + `audio_session`.
* **Worker Python en Colab (`app/assets/colab_worker/`):**
  * `pdf_prepare.py`: Extracción con PyMuPDF (`fitz`), limpieza de encabezados/pies de página y saltos con guión, detección de PDFs escaneados (`SCANNED_PDF_DETECTED`), tabla de contenidos y segmentación en lotes TTS.
  * `tts_runner.py`: Motores intercambiables (**Qwen3-TTS**, **Kokoro-82M**, **Chatterbox Multilingual**) + normalización `-16 LUFS` y codificación Ogg Opus con FFmpeg.
* **Protección de runtimes:** Reader solo reutiliza y apaga runtimes creados por la propia app (registrados en SQLite), nunca toca tus notebooks abiertos en Colab web.

## Inicio rápido en tu PC (Hot Reload en Android)
1. Configura tu proyecto gratuito de GCP y OAuth siguiendo [`docs/SETUP_COLAB_OAUTH.md`](docs/SETUP_COLAB_OAUTH.md).
2. Conecta tu Android por USB o Depuración inalámbrica (ADB) y ejecuta:
   ```bash
   ./scripts/deploy_adb.sh dev
   ```
3. Para dejar instalada la versión release (APK sin Play Store):
   ```bash
   ./scripts/deploy_adb.sh release
   ```

## Pruebas automatizadas
```bash
# Pruebas Dart / Flutter
cd app && flutter analyze && flutter test

# Pruebas de los workers Python
python3 -m unittest discover -s tests -v
```
