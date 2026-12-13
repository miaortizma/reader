# Guía de Configuración: Google Colab MCP, OAuth Android y Hot Reload por ADB

Esta guía te toma ~5 minutos una sola vez y **no tiene costo en GCP** (las GPUs salen de tu cuenta de Google Colab Free, Pro o Pro+).

---

## 1. Habilitar Colab API en Google Cloud (gratis)

1. Abre [Google Cloud Console](https://console.cloud.google.com/) y crea un proyecto nuevo (por ejemplo `reader-colab-mcp`).
2. Habilita la API oficial de Google Colab:
   ```bash
   gcloud services enable colaboratory.googleapis.com --project TU_PROJECT_ID
   ```
   *(También puedes buscar **"Colaboratory API"** en *APIs y servicios → Biblioteca* y pulsar **Habilitar**).*
3. En **Google Auth Platform / Pantalla de consentimiento OAuth**:
   * Tipo de usuario: **Externo** (modo *Testing* — no requiere verificación pública).
   * Añade tu propio correo de Google en **Usuarios de prueba (Test users)**.
   * En *Alcances (Scopes)* añade: `https://www.googleapis.com/auth/colaboratory`.

> **Nota:** En modo *Testing*, los `refresh_token` de Google expiran cada 7 días; la app lo detecta automáticamente y te pedirá tocar *"Conectar con Google"* de nuevo.

---

## 2. Crear tu Android OAuth Client ID (Debug y Release)

Google exige **un Android OAuth Client ID distinto** por cada pareja `(packageName, SHA-1)`. En este proyecto:
* **Desarrollo (`flutter run`):** `com.miaortizma.reader.debug` (`Reader Dev`)
* **Release (`app-release.apk`):** `com.miaortizma.reader` (`Reader`)

### 2.1. Obtener el `SHA-1` de desarrollo (`debug.keystore`)
```bash
keytool -list -v -keystore ~/.android/debug.keystore \
  -alias androiddebugkey -storepass android -keypass android | grep SHA1
```

### 2.2. Crear el cliente en GCP
1. Ve a **APIs y servicios → Credenciales → Crear credenciales → ID de cliente OAuth**.
2. Tipo de aplicación: **Android**.
3. Nombre del paquete: `com.miaortizma.reader.debug`.
4. Huella digital del certificado SHA-1: pega el `SHA-1` del paso anterior.
5. Google te dará un Client ID como:
   ```text
   123456789012-abcdefg.apps.googleusercontent.com
   ```
6. Tu **Redirect Scheme** (Client ID invertido) será:
   ```text
   com.googleusercontent.apps.123456789012-abcdefg
   ```
   Y tu **Redirect URL** completa:
   ```text
   com.googleusercontent.apps.123456789012-abcdefg:/oauth2redirect
   ```

### 2.3. Configurar el Redirect Scheme en Gradle
Pasa la propiedad en `app/android/gradle.properties` (o como variable de entorno):
```properties
COLAB_OAUTH_SCHEME_DEBUG=com.googleusercontent.apps.123456789012-abcdefg
```
*(Para builds `release`, repite el proceso creando tu llave `upload-keystore.jks`, un cliente OAuth con paquete `com.miaortizma.reader` y `COLAB_OAUTH_SCHEME_RELEASE=...`, más `app/android/key.properties`.)*

---

## 3. Atajo rápido de prueba (Token Dev desde Colab CLI)

Si quieres probar la app en el celular **antes** de crear el cliente OAuth de Android:
```bash
pip install google-colab-cli
colab --auth oauth2 sessions
```
Luego copia el access token renovado y pégalo en la app: **Pestaña Colab GPU → botón "Token Dev"** junto con tu `GCP Quota Project ID`.

---

## 4. Conectar tu Android por USB o Wi-Fi Debug (Hot Reload < 1s)

1. En tu celular: **Ajustes → Acerca del teléfono** → toca 7 veces *Número de compilación*.
2. Entra a **Opciones de desarrollador** y activa:
   * **Depuración por USB** (para cable), y/o
   * **Depuración inalámbrica** (Android 11+, para Wi-Fi sin cables).
3. Para Wi-Fi Debug (emparejamiento único):
   ```bash
   adb pair <IP_DEL_CELULAR>:<PUERTO_EMPAREJAMIENTO>
   adb connect <IP_DEL_CELULAR>:<PUERTO_CONEXION>
   ```
4. Lanza la app desde tu PC con **Hot Reload**:
   ```bash
   ./scripts/deploy_adb.sh dev
   ```
5. Cuando tengas una versión estable lista para usar sin PC, instala el APK release conservando tus libros:
   ```bash
   ./scripts/deploy_adb.sh release
   ```
