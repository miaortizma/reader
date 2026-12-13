# Task Handoff para Agente Local (Windows) — `miaortizma/reader`

> **Instrucción para el agente local:** Lee este archivo completo y ejecuta las tareas en orden en la máquina **Windows** del usuario. Automatiza todo lo posible por PowerShell (`keytool`, `gh`, `adb`, `flutter`) y pide intervención del usuario únicamente para los clics en Google Cloud Console y la autorización en el celular Android.

---

## 1. Estado actual del repositorio (ya completado en remoto)

El repositorio `https://github.com/miaortizma/reader` (rama `main`) ya contiene la **Fase 1 (MVP Flutter Android + Colab MCP)** completamente construida y verificada:

* **App Flutter (`app/`, `minSdk = 24`, Android):**
  * `lib/core/auth/colab_auth_service.dart`: Google OAuth 2.0 PKCE (`flutter_appauth` con `access_type=offline`, `prompt=consent`, manejo de expiración `invalid_grant` a 7 días) + modo respaldo *Token Dev* + soporte de `--dart-define`.
  * `lib/core/colab/mcp_client.dart`: Cliente Streamable HTTP JSON-RPC/SSE para `https://colaboratory.googleapis.com/mcp` con `reattach` (`DEADLINE_EXCEEDED`/`UNAVAILABLE`).
  * `lib/core/colab/file_client.dart`: Transferencia HTTP vía `ConnectionInfo` (`PUT /api/contents/content/...` en chunks de 6 MB, `GET /files/content/...`, renovación preventiva y 1 reintento en HTTP 404).
  * `lib/core/colab/runtime_manager.dart`: Propiedad estricta de runtimes (nunca reutiliza ni borra notebooks ajenos), fallback `L4 -> T4 -> A100` y kill-switch de GPUs activas.
  * `lib/data/db/reader_database.dart` (`sqflite`), `lib/services/conversion_service.dart`, `lib/services/audio_player_service.dart` (`just_audio` con `setAudioSources` / `addAudioSource` + `audio_session`), y pantallas Material 3 (`LibraryScreen`, `UploadPdfSheet`, `PlayerScreen`, `SettingsScreen`).
  * `android/app/build.gradle.kts`: `applicationIdSuffix = ".debug"` (`Reader Dev` vs `Reader`), `manifestPlaceholders["appAuthRedirectScheme"]` leídos desde `COLAB_OAUTH_SCHEME_DEBUG` / `COLAB_OAUTH_SCHEME_RELEASE`, y firma release automática si existe `app/android/key.properties`.
* **Workers Python embebidos (`app/assets/colab_worker/`):**
  * `pdf_prepare.py`: PyMuPDF + TOC + limpieza TTS + detección de PDFs escaneados (`SCANNED_PDF_DETECTED`) + salida JSON con marcadores `<<<READER_JSON_START>>>...<<<READER_JSON_END>>>`.
  * `tts_runner.py`: Motores `Qwen3-TTS`, `Kokoro-82M`, `Chatterbox Multilingual` + FFmpeg `-16 LUFS` a `.ogg` (Opus).
* **CI/CD ya en `main`:** `.github/workflows/release-apk.yml` (manual `workflow_dispatch` o tags `v*`) que lee los Secrets de GitHub, compila APKs `--split-per-abi` firmados y pre-configurados, y los adjunta directamente a GitHub Releases.
* **Pruebas verificadas:** `flutter analyze` (0 issues), `flutter test` (7/7), `python3 -m unittest discover -s tests -v` (5/5), y builds `debug` y `release` compilados sin errores.

---

## 2. Reglas de seguridad obligatorias

* **NUNCA** guardar `upload-keystore.jks`, `*.keystore`, `key.properties`, contraseñas ni tokens en commits de Git.
* Guardar el keystore definitivo fuera del repositorio, en `%USERPROFILE%\.reader-keys\`.
* No pedir al usuario pegar tokens personales en texto plano si se puede usar `gh secret set` / flujo OAuth directo en el celular.

---

## 3. Tareas a ejecutar por el agente local (en orden)

### Tarea 1 — Verificar e instalar dependencias locales en Windows
1. Asegurar que el repo local esté actualizado:
   ```powershell
   git pull origin main
   ```
2. Buscar `keytool.exe` en Windows:
   ```powershell
   $keytool = (Get-ChildItem "C:\Program Files\Android","C:\Program Files\Java","C:\Program Files\Eclipse Adoptium" -Filter keytool.exe -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1).FullName
   ```
   * Si `$keytool` está vacío, instalar Temurin JDK 17 con:
     ```powershell
     winget install --id EclipseAdoptium.Temurin.17.JDK -e --accept-source-agreements --accept-package-agreements
     ```
     y recargar el `PATH` (o localizar el `keytool.exe` recién instalado).
3. Verificar `flutter --version`, `adb version` y `gh auth status` (si falta alguno, informar al usuario e instalar/autenticar).

---

### Tarea 2 — Generar el keystore definitivo de release y obtener ambos `SHA-1`
1. Crear carpeta segura fuera del repo:
   ```powershell
   $keysDir = "$env:USERPROFILE\.reader-keys"
   New-Item -ItemType Directory -Force -Path $keysDir | Out-Null
   ```
2. Si `$keysDir\upload-keystore.jks` no existe, generarlo con una contraseña fuerte (pedir o generar una aleatoria segura y guardarla en `$keysDir\keystore-info.txt` protegido localmente):
   ```powershell
   & $keytool -genkeypair -v `
     -keystore "$keysDir\upload-keystore.jks" `
     -keyalg RSA -keysize 2048 -validity 10000 `
     -alias reader `
     -storepass "<STORE_PASS>" -keypass "<STORE_PASS>" `
     -dname "CN=Reader, OU=Mobile, O=MiaOrtizMa, L=Bogota, S=Cundinamarca, C=CO"
   ```
3. Extraer y mostrar claramente al usuario **ambos `SHA-1`**:
   * **Release (`com.miaortizma.reader`):**
     ```powershell
     & $keytool -list -v -keystore "$keysDir\upload-keystore.jks" -alias reader -storepass "<STORE_PASS>" | Select-String "SHA1:"
     ```
   * **Debug (`com.miaortizma.reader.debug`)** — si `%USERPROFILE%\.android\debug.keystore` no existe aún, correr primero un build rápido o generarlo y leer su `SHA-1`:
     ```powershell
     & $keytool -list -v -keystore "$env:USERPROFILE\.android\debug.keystore" -alias androiddebugkey -storepass android -keypass android | Select-String "SHA1:"
     ```
4. Configurar firma local en `app/android/key.properties` (archivo ignorado por `.gitignore`) apuntando al keystore:
   ```properties
   storePassword=<STORE_PASS>
   keyPassword=<STORE_PASS>
   keyAlias=reader
   storeFile=<RUTA_CON_SLASHES_NORMALES>/upload-keystore.jks
   ```
   *(Asegurar que `storeFile` use `/` en vez de `\` en Java Properties).*

---

### Tarea 3 — Guiar al usuario en Google Cloud Console (solo 1 vez, gratis)
Presentar al usuario los valores exactos listos para copiar y pedirle que haga estos 4 pasos en [Google Cloud Console](https://console.cloud.google.com/):
1. Crear (o elegir) un proyecto GCP gratuito (no requiere billing) y anotar su **Project ID**.
2. Habilitar **`Colaboratory API`** (`colaboratory.googleapis.com`):
   * Si el usuario tiene `gcloud` autenticado, el agente puede correr:
     ```powershell
     gcloud services enable colaboratory.googleapis.com --project <PROJECT_ID>
     ```
   * Si no, habilitarla desde *APIs y servicios → Biblioteca*.
3. Configurar **Pantalla de consentimiento OAuth**:
   * Tipo: **Externo** (modo *Testing*).
   * Añadir el Gmail del usuario en **Usuarios de prueba (Test users)**.
   * Añadir scope `https://www.googleapis.com/auth/colaboratory`.
4. Crear **2 IDs de cliente OAuth tipo Android** (Google exige un cliente por pareja `packageName + SHA-1`):
   * **Cliente Release:** paquete `com.miaortizma.reader` + `SHA-1` de `upload-keystore.jks`.
   * **Cliente Debug:** paquete `com.miaortizma.reader.debug` + `SHA-1` de `debug.keystore`.
5. Pedir al usuario únicamente los **3 valores públicos** resultantes:
   * `GCP_PROJECT_ID`
   * `RELEASE_CLIENT_ID` (ej. `123456-aaaa.apps.googleusercontent.com`)
   * `DEBUG_CLIENT_ID` (ej. `123456-bbbb.apps.googleusercontent.com`)

> Calcular automáticamente los schemes invertidos:
> Si el Client ID es `<PREFIX>.apps.googleusercontent.com`, entonces:
> * `SCHEME` = `com.googleusercontent.apps.<PREFIX>`
> * `REDIRECT_URL` = `com.googleusercontent.apps.<PREFIX>:/oauth2redirect`

---

### Tarea 4 — Cargar GitHub Secrets y publicar el Release `v0.1.1` firmado vía GitHub Actions
Con `gh` autenticado en `miaortizma/reader`, cargar los 7 secrets automáticamente desde PowerShell (sin que el usuario copie Base64 a mano):

```powershell
$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes("$keysDir\upload-keystore.jks"))
$b64 | gh secret set ANDROID_KEYSTORE_BASE64 -R miaortizma/reader
"<STORE_PASS>" | gh secret set ANDROID_KEYSTORE_PASSWORD -R miaortizma/reader
"reader" | gh secret set ANDROID_KEY_ALIAS -R miaortizma/reader
"<STORE_PASS>" | gh secret set ANDROID_KEY_PASSWORD -R miaortizma/reader
"<RELEASE_CLIENT_ID>" | gh secret set COLAB_OAUTH_CLIENT_ID -R miaortizma/reader
"<RELEASE_SCHEME>" | gh secret set COLAB_OAUTH_SCHEME_RELEASE -R miaortizma/reader
"<GCP_PROJECT_ID>" | gh secret set COLAB_QUOTA_PROJECT -R miaortizma/reader
```

Luego disparar el workflow y verificar que cree el Release `v0.1.1` con los APKs adjuntos:
```powershell
gh workflow run release-apk.yml -R miaortizma/reader -f tag=v0.1.1
gh run list -R miaortizma/reader --workflow release-apk.yml --limit 3
```

---

### Tarea 5 — Configurar entorno local (Hot Reload en Android por USB o Wi-Fi ADB)
1. Agregar los schemes en `app/android/gradle.properties` (o pasarlos por variables de entorno locales — no commitear datos personales del usuario si prefiere mantener el repo genérico, o crear un `scripts/run_dev.ps1` local ignorado en `.gitignore`):
   ```properties
   COLAB_OAUTH_SCHEME_DEBUG=<DEBUG_SCHEME>
   COLAB_OAUTH_SCHEME_RELEASE=<RELEASE_SCHEME>
   ```
2. Verificar conexión ADB con el celular Android del usuario (USB o *Depuración inalámbrica* `adb pair <IP>:<PORT>` + `adb connect <IP>:<PORT>`):
   ```powershell
   adb devices
   ```
3. Lanzar la app en el celular con **Hot Reload**:
   ```powershell
   cd app
   flutter run `
     --dart-define=COLAB_OAUTH_CLIENT_ID=<DEBUG_CLIENT_ID> `
     --dart-define=COLAB_OAUTH_REDIRECT_URL=<DEBUG_SCHEME>:/oauth2redirect `
     --dart-define=COLAB_QUOTA_PROJECT=<GCP_PROJECT_ID>
   ```
4. **Checklist de validación end-to-end en el celular:**
   * [ ] Tocar **Colab GPU → Conectar con Google** (verifica que Chrome Custom Tabs redirige de vuelta a `Reader Dev`).
   * [ ] Tocar **Probar MCP** (verifica que muestra el plan Colab y las GPUs elegibles `T4`/`L4`).
   * [ ] Ir a **Biblioteca → Subir PDF** con un PDF corto (1–3 páginas en español o inglés) y convertirlo.
   * [ ] Confirmar que descarga el Lote 1 `.ogg`, reproduce offline en `PlayerScreen` y apaga automáticamente la GPU al terminar (`Runtimes propios activos: 0`).

---

### Tarea 6 — Siguientes mejoras (Fase 3, tras validar el flujo real)
Una vez validado el flujo real en el celular con Hot Reload:
1. Añadir **`audio_service`** para controles nativos en pantalla bloqueada y auriculares Bluetooth (`FOREGROUND_SERVICE_MEDIA_PLAYBACK`).
2. Añadir **`flutter_foreground_task`** para conversiones largas con pantalla apagada (`POST_NOTIFICATIONS` en Android 13+, `FOREGROUND_SERVICE_DATA_SYNC` en Android 14+, comunicación por puertos entre isolates).
3. Refinar UI del reproductor y añadir texto sincronizado por `chunk_timings`.
