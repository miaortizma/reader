# Auditoría Beta-Tester & UI/UX — Reader (Android)

**Fecha:** 2026-12-21  
**Perfil evaluado:** Usuario primerizo de Google Play Store en **Galaxy S25 Ultra** (pantalla grande, 120 Hz, gestos) y teléfonos compactos de **360 px** de ancho.  
**Alcance inspeccionado:**
- Capturas reales de emulador: `build/emulator_rsi_50096428783/01_library.png`, `02_settings.png`.
- Capturas de layout responsive (S25 y 360 px): `build/rsi_screenshots/library_s25.png`, `library_compact.png`, `settings_s25.png`, `settings_compact.png`.
- Código fuente UI: `app/lib/main.dart`, `app/lib/widgets/offline_status_bar.dart`, `app/lib/features/library/library_screen.dart`, `app/lib/features/upload/upload_sheet.dart`, `app/lib/features/player/player_screen.dart`, `app/lib/features/settings/settings_screen.dart`.

---

## Resumen Ejecutivo

**Veredicto general:** La base funcional de Reader (conversión offline con Kokoro-82M, lector karaoke continuo, TOC jerárquico y soporte opcional de Colab GPU) es sólida y técnicamente impresionante, pero **la experiencia actual se siente como una herramienta de ingeniería/desarrollador en lugar de una app de audiolibros lista para Play Store**.

Un usuario promedio que instala Reader buscando *"convertir mis PDFs a audiolibros offline"* se encuentra en los primeros 10 segundos con:
1. Una barra superior técnica con `CPU 0% | RAM 398 MB` y un estado `OFFLINE • Modelo pendiente` que no hace nada al tocarlo.
2. Una pestaña principal llamada **`Colab GPU`** que contradice el posicionamiento 100% offline y genera carga cognitiva inmediata.
3. Jerga interna expuesta por toda la app (`INT8`, `lotes`, `Runtimes propios activos`, `Motor TTS`).
4. Detalles de fricción en el reproductor (iconos de `±10s` que en realidad saltan `±15s`, jitter horizontal en el karaoke, buscador del índice que no limpia el texto, y falta de controles de confort de lectura como tamaño de fuente o modo sepia).

**Puntuación actual de madurez Play Store:** **6.2 / 10** (funcional y estable, pero necesita una ronda enfocada de pulido UX/UI para cruzar el umbral de 8.5+ y retener usuarios orgánicos).

---

## P0 — Fricción Crítica de UX (Bloqueantes para primera impresión y confianza)

### P0.1 — Pestaña inferior llamada "Colab GPU" rompe la promesa "100% Offline"
- **Archivos:** `app/lib/main.dart:84-99`, `app/lib/features/settings/settings_screen.dart:181`
- **Evidencia visual:** `01_library.png`, `02_settings.png`
- **Crítica de usuario:** En la barra de navegación solo hay dos pestañas: `Biblioteca` y `Colab GPU`. Para un lector común, "Colab GPU" suena a hardware técnico obligatorio o servicio de pago. Además, al tocarla el título cambia a `"Ajustes de Motores TTS"` (inconsistencia de etiquetado), y el usuario descubre ahí el modelo offline que realmente necesitaba.
- **Acción concreta:**
  - Renombrar el destino de `NavigationBar` a **`Ajustes`** (icono `Icons.tune` / `Icons.settings_outlined`).
  - Cambiar el `AppBar` de `SettingsScreen` a **`Ajustes`**.
  - Reorganizar la pantalla por prioridad del usuario: (1) **Voz Offline** (estado y descarga), (2) **Lectura y Audio** (tema, tamaño de texto, voz predeterminada), y (3) **Aceleración en la nube — Google Colab (Opcional / Avanzado)** en un `ExpansionTile` colapsado por defecto.

### P0.2 — Barra superior persistente con `CPU 0% | RAM 398 MB` y estado no accionable
- **Archivos:** `app/lib/widgets/offline_status_bar.dart:68-146`, `app/lib/main.dart:62-75`
- **Evidencia visual:** `01_library.png`, `02_settings.png`, `library_compact.png`
- **Crítica de usuario:**
  - Ver `RAM 398 MB` y `CPU 0%` permanentemente arriba (incluso con la biblioteca vacía o leyendo un libro) genera desconfianza ("¿por qué esta app me consume 400 MB sin hacer nada?") y estética de benchmark técnico.
  - Cuando muestra `OFFLINE • Modelo pendiente`, el usuario intenta tocar la barra para descargar el modelo y **no ocurre nada** (no tiene `InkWell` ni acción).
  - En `360 px` el espacio horizontal queda saturado y el texto se trunca.
  - Ocupa altura vertical fija encima de `PlayerScreen`, restando inmersión.
- **Acción concreta:**
  - Ocultar `CPU` y `RAM` por defecto (dejarlos opcionales mediante un switch `"Mostrar monitor de recursos"` en Ajustes, o mostrarlos únicamente como subtítulo discreto dentro de la tarjeta de progreso mientras se convierte).
  - Si el modelo local falta, mostrar una **tarjeta de bienvenida accionable** en `LibraryScreen` (`"Descarga la voz offline (~132 MB) para convertir sin internet"` + botón `Descargar ahora`) en vez de un texto pasivo en la barra superior.
  - Ocultar `OfflineStatusBar` cuando se está dentro de `PlayerScreen` para lograr lectura a pantalla limpia.

### P0.3 — Bug de confianza en reproductor: iconos de `±10s` saltan `±15s` y botón Play descentrado
- **Archivos:** `app/lib/features/player/player_screen.dart:1065-1111`
- **Crítica de usuario:**
  - Los botones muestran `Icons.replay_10` y `Icons.forward_10`, pero ejecutan `Duration(seconds: -15)` y `Duration(seconds: 15)` con tooltip `-15s` / `+15s`. Un beta-tester lo detecta inmediatamente.
  - El botón `PopupMenuButton` de velocidad (`1.0x`) comparte el mismo `Row(mainAxisAlignment: MainAxisAlignment.center)` a la derecha, lo que desplaza el botón **Play/Pause** hacia la izquierda del eje central.
  - El `Slider` (`player_screen.dart:1046-1052`) llama a `player.seek(...)` en cada frame de `onChanged` en vez de esperar a `onChangeEnd`, provocando tartamudeo de audio al arrastrar.
  - Falta `SafeArea(top: false)` en `_buildCompactControls` (`player_screen.dart:1025-1115`), dejando los botones pegados a la barra de gestos de Android (visible en S25 Ultra).
- **Acción concreta:**
  - Alinear iconos y comportamiento: usar `Icons.replay_10` / `Icons.forward_10` con `±10s` (o iconos personalizados de `15` si se mantiene `±15s`).
  - Reestructurar la fila de controles para centrar **Play/Pause** matemáticamente (ej. `Row` simétrica: `[Velocidad]` — `[-10s]` — `[Play/Pause]` — `[+10s]` — `[Sleep Timer / Índice]`).
  - Usar estado local `_dragValueMs` en el `Slider` y llamar a `player.seek` únicamente en `onChangeEnd`.
  - Envolver `_buildCompactControls` en `SafeArea(top: false)`.

### P0.4 — Eliminación destructiva sin confirmación (libros y modelo offline)
- **Archivos:** `app/lib/features/library/library_screen.dart:220-222`, `app/lib/features/settings/settings_screen.dart:271-291`
- **Crítica de usuario:** Tocar `Eliminar` en el menú de un libro borra al instante el PDF, todos los audios ya generados y el progreso de lectura sin diálogo de confirmación ni opción de deshacer. Igual con `Eliminar modelo` (borra 132 MB de inmediato).
- **Acción concreta:** Añadir `showDialog<bool>` de confirmación con botón destructivo en `colorScheme.error` antes de ejecutar `deleteBook` y `deleteLocalKokoroModel`.

### P0.5 — Buscador de secciones/TOC no limpia el texto escrito al pulsar `X`
- **Archivos:** `app/lib/features/player/player_screen.dart:701-721`
- **Crítica de usuario:** Al buscar un capítulo y pulsar el botón `Icons.close`, la lista vuelve a mostrar todo pero el texto escrito permanece atascado dentro del `TextField` porque el campo no tiene `TextEditingController`.
- **Acción concreta:** Declarar `final _searchController = TextEditingController();`, pasarlo al `TextField`, limpiarlo en `onPressed` (`_searchController.clear(); setState(() => _searchQuery = '');`) y hacer `dispose()` correctamente.

---

## P1 — Pulido Visual, Jerarquía y Confort de Lectura

### P1.1 — Estado vacío de Biblioteca y flujo de carga demasiado técnicos
- **Archivos:** `app/lib/features/library/library_screen.dart:104-128`, `app/lib/features/upload/upload_sheet.dart:78-202`
- **Evidencia visual:** `01_library.png`
- **Crítica de usuario:**
  - El estado vacío menciona `"Kokoro-82M (o usa Google Colab GPU)"` y no tiene botón CTA centrado; obliga a buscar el FAB abajo a la derecha.
  - En `UploadPdfSheet`, antes de importar el primer PDF el usuario ve 5 controles técnicos de golpe (`Motor TTS`, `Idioma`, `Voz`, `Switch`, `Título`). Además, si el usuario cambia de PDF tras haber elegido uno, `_titleController` no se actualiza porque comprueba `if (_titleController.text.trim().isEmpty)` (`upload_sheet.dart:44`).
- **Acción concreta:**
  - Reescribir el copy del estado vacío a lenguaje humano: *"Convierte tus PDFs en audiolibros 100% privados y sin internet"* + botón `FilledButton.icon` centrado (`Elegir mi primer PDF`).
  - En `UploadPdfSheet`, destacar el selector de PDF como una tarjeta/dropzone punteada o tonal con nombre y tamaño del archivo; mostrar por defecto solo **PDF + Título + Voz**, y mover **Motor TTS** e **Idioma** a un acordeón `"Opciones avanzadas"`. Actualizar el título automáticamente si coincidía con el nombre del archivo anterior.

### P1.2 — Jerga técnica interna expuesta ("lotes", "INT8", "Runtimes propios activos")
- **Archivos:** `app/lib/features/library/library_screen.dart:170-174`, `app/lib/features/player/player_screen.dart:739, 863, 937`, `app/lib/features/settings/settings_screen.dart:213, 415-433`
- **Evidencia visual:** `02_settings.png`
- **Crítica de usuario:** Un lector quiere saber *"¿Cuánto falta para escuchar mi libro?"* y *"¿Cuántos minutos dura?"*, no `"Listo offline (14 lotes)"` ni `"Modelo cuantizado INT8"`. Además, en `02_settings.png` la tarjeta `"Control de GPUs de Reader"` ocupa espacio prominente incluso cuando Google Colab **no está conectado**.
- **Acción concreta:**
  - Reemplazar `"lotes"` por `"fragmentos"` o mostrar porcentaje + duración total (ej. `Listo offline • 38 min`, `Convirtiendo • 45%`).
  - En Ajustes, ocultar `"Control de GPUs de Reader"` cuando `creds == null`.
  - Cambiar `"Modelo cuantizado INT8 (~132 MB)"` por `"Paquete de voz offline (~132 MB)"`.

### P1.3 — Tarjetas de Biblioteca sin identidad de libro, botones apilados y último libro tapado por el FAB
- **Archivos:** `app/lib/features/library/library_screen.dart:129-139, 184-300`
- **Evidencia visual:** `library_compact.png`, `library_s25.png`
- **Crítica de usuario:**
  - En `library_compact.png` y `library_s25.png`, los botones `Escuchar` y `Convertir` se apilan en 2 líneas dentro del `Wrap`, dejando espacio muerto a la derecha y alargando la tarjeta.
  - `ListView.builder` usa `padding: EdgeInsets.all(12)` — el último libro queda tapado por el FAB `Subir PDF`.
  - Falta miniatura/portada del libro y barra de progreso de lectura (no solo de conversión).
  - El botón manual de `Icons.refresh` en el AppBar (`library_screen.dart:26-33`) sobra en una app local; el gesto estándar en Android es pull-to-refresh.
- **Acción concreta:**
  - Cambiar el padding de la lista a `EdgeInsets.fromLTRB(16, 12, 16, 96)` y envolver en `RefreshIndicator` (eliminando `Icons.refresh` del AppBar).
  - Hacer toda la tarjeta tocable (`InkWell`) para abrir `PlayerScreen`, añadir una portada/monograma lateral (`48x64` con borde redondeado), un pill de estado compacto y botones en una sola `Row` equilibrada.

### P1.4 — Lector Karaoke: jitter de texto al resaltar palabras y falta de controles de lectura (`Aa` / Sepia / Oscuro)
- **Archivos:** `app/lib/features/player/player_screen.dart:455-662`
- **Crítica de usuario:**
  - En `_buildHighlightedWords` (`player_screen.dart:647-655`), la palabra activa cambia a `FontWeight.w700` y las pasadas a `w500` mientras las futuras están en `w400`. Cambiar el grosor de fuente en tiempo real provoca **saltos horizontales de línea (reflow)** molestos al leer.
  - El fondo `backgroundColor: colorScheme.primary` en `TextSpan` dibuja un rectángulo rígido sin padding ni bordes redondeados.
  - El tamaño de fuente está fijo en `20`/`21` px; no hay forma de ajustarlo ni activar un modo **Sepia / Papel** para lectura prolongada.
  - `_speed` (`player_screen.dart:27`) se inicializa siempre en `1.0` en lugar de leer `player.speed`, desincronizándose visualmente si el usuario sale y vuelve al libro.
- **Acción concreta:**
  - Mantener `FontWeight` constante en todo el párrafo y resaltar la palabra activa con color de texto + fondo suave (`colorScheme.primaryContainer`) o subrayado sutil, eliminando el jitter horizontal.
  - Añadir botón **`Aa`** en el `AppBar` de `PlayerScreen` con un bottom sheet de confort: tamaño de fuente (`16`–`28 px`), tema de lectura (`Claro` / `Sepia` / `Oscuro AMOLED`), y **Temporizador de apagado (Sleep Timer)**.
  - Inicializar `_speed = widget.appState.playerService.player.speed;` en `initState`.

### P1.5 — TOC saturado en 360 px y botón ambiguo en el AppBar
- **Archivos:** `app/lib/features/player/player_screen.dart:283-290, 723-749, 877-915`
- **Crítica de usuario:**
  - Alternar entre lectura y TOC con `Icons.toc` / `Icons.text_fields` sin etiqueta no deja claro cómo volver al texto o qué hace el icono `T`.
  - Cada fila de capítulo en `_buildHierarchicalTocList` tiene **dos `IconButton` en `trailing`** (`play_arrow_rounded` + `expand_more`), pese a que tocar la fila completa ya reproduce. En pantallas de `360 px` con capítulos de nivel 2 (`indent = 32`), esto estrangula el título del capítulo.
  - En `settings_compact.png`, el botón `"Conectar con Google"` se parte en dos líneas dentro del botón por falta de espacio horizontal.
- **Acción concreta:**
  - Eliminar el `IconButton` redundante de `play_arrow_rounded` en `trailing` de los capítulos (dejar solo `expand_more` si tiene sub-fragmentos).
  - Mostrar el TOC como un **Bottom Sheet deslizable** (estándar Audible/Kindle) con botón explícito `Índice` en el AppBar o dock inferior, en vez de reemplazar toda la pantalla.
  - Ajustar copy corto en botones de Ajustes (`Conectar Google`, `Descargar (132 MB)`) para evitar wrap en `360 px`.

---

## P2 — Deleite y Pulido Nivel Play Store

### P2.1 — Identidad visual editorial (salir del Material 3 por defecto)
- **Archivos:** `app/lib/main.dart:48-61`
- **Evidencia visual:** `01_library.png`, `02_settings.png`
- **Crítica:** El tema `ColorScheme.fromSeed(0xFF3F51B5)` con `Card` elevadas genéricas se ve como plantilla por defecto de Flutter.
- **Acción concreta:** Definir un `ThemeData` con identidad de lectura (tarjetas planas con `surfaceContainerLow` + borde `outlineVariant` de `1px` para nitidez en AMOLED, tipografía con buena jerarquía para títulos y opción serif para el cuerpo del lector, y selector de `ThemeMode` persistido).

### P2.2 — Mini-reproductor persistente sobre el `NavigationBar`
- **Archivos:** `app/lib/main.dart:76-100`
- **Crítica:** Al salir de `PlayerScreen` hacia `Biblioteca` mientras un libro sigue sonando, el audio desaparece visualmente.
- **Acción concreta:** Mostrar un **Mini-Player** compacto (portada/icono, título del libro, capítulo actual, botón Play/Pause y barra de progreso fina de 2px) anclado justo encima del `NavigationBar` cuando `playerService.currentBookId != null`.

### P2.3 — Mensajes de error humanos y feedback háptico
- **Archivos:** `app/lib/features/library/library_screen.dart:284`, `app/lib/features/player/player_screen.dart:260`, `app/lib/features/upload/upload_sheet.dart:68-70`
- **Crítica:** Los `SnackBar` muestran excepciones crudas (`Error: $e`), y en `UploadPdfSheet` un fallo en `startConversion` solo hace `debugPrint`.
- **Acción concreta:** Crear un formateador de errores amigables (ej. sin espacio, modelo faltante, PDF sin texto/escaneado) y añadir `HapticFeedback.selectionClick()` / `lightImpact()` en Play/Pause, saltos de tiempo y toque de oraciones en el karaoke.

---

## Ronda de Pulido UI/UX — Checklist Ejecutable

### Fase 1: Quick Wins Críticos (Alto impacto, bajo riesgo)
- [ ] Renombrar pestaña `Colab GPU` → `Ajustes` (`main.dart`) y AppBar → `Ajustes` (`settings_screen.dart`).
- [ ] Ocultar telemetría `CPU / RAM` por defecto y hacer la barra de estado accionable o sustituir `"Modelo pendiente"` por card CTA en Biblioteca (`offline_status_bar.dart`, `library_screen.dart`).
- [ ] Corregir inconsistencia `±10s` vs `±15s`, centrar Play/Pause, añadir `SafeArea(top: false)` y mover `player.seek` a `onChangeEnd` (`player_screen.dart`).
- [ ] Agregar diálogo de confirmación antes de eliminar un libro o el modelo local (`library_screen.dart`, `settings_screen.dart`).
- [ ] Añadir `TextEditingController` al buscador de secciones para que el botón `X` limpie el texto (`player_screen.dart`).
- [ ] Sincronizar `_speed` inicial con `player.speed` (`player_screen.dart`).
- [ ] Añadir `padding` inferior (`96 px`) al `ListView` de Biblioteca para despejar el FAB y usar `RefreshIndicator` (`library_screen.dart`).

### Fase 2: Experiencia de Lectura y Jerarquía
- [ ] Eliminar jitter horizontal del karaoke manteniendo `FontWeight` constante y resaltado tonal suave (`player_screen.dart`).
- [ ] Añadir menú `Aa` en `PlayerScreen` (tamaño de texto, modo Claro / Sepia / Oscuro AMOLED, Sleep Timer).
- [ ] Simplificar `UploadPdfSheet` (colapsar Motor TTS e Idioma en "Opciones avanzadas" y actualizar título al cambiar PDF).
- [ ] Traducir jerga técnica (`lotes` → `fragmentos`/porcentaje/minutos, `INT8` → `Voz offline`) y ocultar tarjeta de GPUs de Colab cuando no hay cuenta conectada.
- [ ] Limpiar `trailing` redundante en filas del TOC para pantallas de `360 px` y mejorar navegación TOC ↔ Lector.

### Fase 3: Pulido Play Store
- [ ] Rediseñar `_BookCard` con portada/monograma, progreso de escucha y botones en una sola fila.
- [ ] Implementar Mini-Player persistente encima del `NavigationBar` cuando hay audio activo.
- [ ] Refinar `ThemeData` (tarjetas con borde sutil AMOLED-friendly) y añadir feedback háptico + mensajes de error humanos.
