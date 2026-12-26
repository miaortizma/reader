import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/local_tts/pocket_model_manager.dart';
import '../../core/local_tts/wav_utils.dart';
import '../../data/models/book_models.dart';

/// Phonetically balanced ~10–12s scripts designed so Pocket TTS extracts a
/// rich, stable speaker embedding (all vowels, fricatives, plosives, natural
/// intonation + question prosody).
const Map<String, String> kVoiceCloningScripts = {
  'es':
      'Hoy quiero escuchar mis libros con una voz cálida, clara y natural. '
      'El viento suave cruza las montañas mientras el río brilla bajo el sol de la tarde. '
      '¿No es increíble cómo cada historia cobra vida página tras página?',
  'en':
      'Today I want to hear my books read aloud in a warm, clear, and natural voice. '
      'The autumn wind drifts through the quiet valley while bright stars gather above the ridge. '
      'Isn\'t it amazing how every story comes alive page after page?',
};

/// Private on-device Voice Cloning studio: create voice profiles, record guided
/// phonetically-balanced microphone samples or import `.wav` files in Spanish
/// (`ES`) and/or English (`EN`), preview them locally, and delete at any time.
class VoiceProfilesScreen extends StatefulWidget {
  const VoiceProfilesScreen({super.key, required this.appState});

  final ReaderAppState appState;

  @override
  State<VoiceProfilesScreen> createState() => _VoiceProfilesScreenState();
}

class _VoiceProfilesScreenState extends State<VoiceProfilesScreen> {
  final AudioPlayer _previewPlayer = AudioPlayer();

  bool _busy = false;
  String? _playingSampleId;
  StreamSubscription<PlayerState>? _playerSub;

  @override
  void initState() {
    super.initState();
    _playerSub = _previewPlayer.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed && mounted) {
        setState(() => _playingSampleId = null);
      }
    });
  }

  @override
  void dispose() {
    unawaited(_playerSub?.cancel());
    unawaited(_previewPlayer.dispose());
    super.dispose();
  }

  Future<void> _showCreateProfileDialog() async {
    final controller = TextEditingController(
      text: widget.appState.voiceProfiles.isEmpty ? 'Mi Voz' : '',
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nuevo perfil de voz'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Nombre del perfil',
            hintText: 'Ej. Mi Voz, Narrador...',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Crear'),
          ),
        ],
      ),
    );
    final name = controller.text.trim();
    controller.dispose();
    if (ok != true || name.isEmpty) return;

    try {
      await widget.appState.createVoiceProfile(name);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    }
  }

  Future<void> _openGuidedRecorder(String profileId, String language) async {
    if (_busy) return;
    await _previewPlayer.stop();
    if (!mounted) return;
    setState(() => _playingSampleId = null);

    final saved = await showModalBottomSheet<VoiceSampleRecord>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      builder: (ctx) => _GuidedVoiceRecorderSheet(
        appState: widget.appState,
        profileId: profileId,
        language: language,
      ),
    );

    if (saved != null && mounted) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Muestra ${language.toUpperCase()} guardada (${saved.durationSec.toStringAsFixed(1)}s de voz limpia).',
            ),
          ),
        );
    }
  }

  Future<void> _importWavSample(String profileId, String language) async {
    if (_busy) return;
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['wav'],
    );
    if (files.isEmpty || files.first.path == null) return;

    setState(() => _busy = true);
    try {
      final saved = await widget.appState.saveVoiceSample(
        profileId: profileId,
        language: language,
        sourceWavPath: files.first.path!,
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(
                'WAV ${language.toUpperCase()} importado (${saved.durationSec.toStringAsFixed(1)}s).',
              ),
            ),
          );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text('Error importando WAV: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _togglePreview(VoiceSampleRecord sample) async {
    try {
      if (_playingSampleId == sample.id) {
        await _previewPlayer.stop();
        if (mounted) setState(() => _playingSampleId = null);
        return;
      }
      await _previewPlayer.setFilePath(sample.wavPath);
      if (mounted) setState(() => _playingSampleId = sample.id);
      await _previewPlayer.play();
    } catch (e) {
      if (mounted) {
        setState(() => _playingSampleId = null);
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(content: Text('No se pudo reproducir muestra: $e')),
          );
      }
    }
  }

  Future<void> _exportWavSample(
    VoiceProfileRecord profile,
    VoiceSampleRecord sample,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final src = File(sample.wavPath);
      if (!await src.exists()) {
        throw StateError('No se encontró el archivo WAV en el dispositivo.');
      }
      final bytes = await src.readAsBytes();
      final safeName = profile.name
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      final fileName =
          '${safeName.isEmpty ? 'mi_voz' : safeName}_${sample.language}.wav';
      final savedPath = await FilePicker.saveFile(
        dialogTitle: 'Exportar muestra de voz (.wav)',
        fileName: fileName,
        bytes: bytes,
      );
      if (mounted && savedPath != null) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(content: Text('Muestra exportada: $fileName')),
          );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text('Error exportando WAV: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmDeleteProfile(VoiceProfileRecord profile) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Eliminar perfil de voz?'),
        content: Text(
          'Se borrará "${profile.name}" y sus grabaciones locales de tu teléfono.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await widget.appState.deleteVoiceProfile(profile);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.appState,
      builder: (context, _) {
        final profiles = widget.appState.voiceProfiles;
        final colorScheme = Theme.of(context).colorScheme;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Mi Voz (Clonación Offline)'),
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: _busy ? null : _showCreateProfileDialog,
            icon: const Icon(Icons.add),
            label: const Text('Nuevo perfil'),
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              Card(
                color: colorScheme.primaryContainer.withValues(alpha: 0.45),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.lock_outline, color: colorScheme.primary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '100% privado y offline: tus grabaciones de voz se guardan solo en tu teléfono (sin respaldo en la nube). Puedes cambiar el modelo abajo sin volver a grabar tu voz.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _VoiceCloningModelCard(appState: widget.appState),
              const SizedBox(height: 12),
              if (profiles.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      children: [
                        Icon(
                          Icons.record_voice_over_outlined,
                          size: 48,
                          color: colorScheme.primary,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Aún no has creado un perfil de voz',
                          style: Theme.of(context).textTheme.titleMedium,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Te guiaremos con un texto fonéticamente balanceado de ~10 segundos en Español o Inglés para lograr un clonado claro y fiel.',
                          style: Theme.of(context).textTheme.bodySmall,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _showCreateProfileDialog,
                          icon: const Icon(Icons.add),
                          label: const Text('Crear mi primer perfil'),
                        ),
                      ],
                    ),
                  ),
                )
              else
                for (final profile in profiles) ...[
                  _VoiceProfileCard(
                    profile: profile,
                    busy: _busy,
                    playingSampleId: _playingSampleId,
                    onRecord: (lang) => _openGuidedRecorder(profile.id, lang),
                    onImportWav: (lang) => _importWavSample(profile.id, lang),
                    onPreview: _togglePreview,
                    onExportSample: (s) => _exportWavSample(profile, s),
                    onDeleteSample: (s) => widget.appState.deleteVoiceSample(s),
                    onDeleteProfile: () => _confirmDeleteProfile(profile),
                  ),
                  const SizedBox(height: 12),
                ],
            ],
          ),
        );
      },
    );
  }
}

/// Guided teleprompter modal shown BEFORE, DURING, and AFTER recording so the
/// user reads a phonetically balanced script and gets instant quality feedback
/// (duration, loudness, clipping) + audio preview before saving.
class _GuidedVoiceRecorderSheet extends StatefulWidget {
  const _GuidedVoiceRecorderSheet({
    required this.appState,
    required this.profileId,
    required this.language,
  });

  final ReaderAppState appState;
  final String profileId;
  final String language;

  @override
  State<_GuidedVoiceRecorderSheet> createState() =>
      _GuidedVoiceRecorderSheetState();
}

class _GuidedVoiceRecorderSheetState extends State<_GuidedVoiceRecorderSheet> {
  final AudioPlayer _previewPlayer = AudioPlayer();
  Timer? _timer;
  bool _isRecording = false;
  bool _busy = false;
  bool _isPlayingPreview = false;
  int _elapsedSec = 0;
  String? _capturedWavPath;
  VoicePromptQuality? _quality;
  String? _errorText;
  StreamSubscription<PlayerState>? _playerSub;

  String get _script =>
      kVoiceCloningScripts[widget.language] ?? kVoiceCloningScripts['es']!;

  @override
  void initState() {
    super.initState();
    _playerSub = _previewPlayer.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.completed && mounted) {
        setState(() => _isPlayingPreview = false);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_playerSub?.cancel());
    unawaited(_previewPlayer.dispose());
    super.dispose();
  }

  Future<void> _startRecording() async {
    if (_busy || _isRecording) return;
    setState(() {
      _busy = true;
      _errorText = null;
      _quality = null;
    });
    try {
      await _previewPlayer.stop();
      if (_capturedWavPath != null) {
        try {
          final old = File(_capturedWavPath!);
          if (await old.exists()) await old.delete();
        } catch (_) {}
        _capturedWavPath = null;
      }

      final tempPath = await widget.appState.buildTempRecordingPath(
        widget.profileId,
        widget.language,
      );
      await widget.appState.voiceRecorder.startRecording(tempPath);
      if (!mounted) return;
      setState(() {
        _isRecording = true;
        _isPlayingPreview = false;
        _elapsedSec = 0;
      });
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        setState(() => _elapsedSec++);
        if (_elapsedSec >= 18) {
          unawaited(_stopAndValidate());
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() => _errorText = 'No se pudo acceder al micrófono: $e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stopAndValidate() async {
    if (!_isRecording || _busy) return;
    _timer?.cancel();
    _timer = null;
    setState(() {
      _isRecording = false;
      _busy = true;
    });
    try {
      final clip = await widget.appState.voiceRecorder.stopRecording();
      if (clip == null) {
        setState(() => _errorText = 'No se capturó audio. Inténtalo de nuevo.');
        return;
      }
      final bytes = await File(clip.path).readAsBytes();
      final decoded = WavUtils.decodePcm16Wav(bytes);
      final quality = WavUtils.analyzeVoicePrompt(decoded);
      if (!mounted) return;
      setState(() {
        _capturedWavPath = clip.path;
        _quality = quality;
        _errorText = quality.isAcceptable ? null : quality.issueMessage;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _errorText = 'Error analizando la grabación: $e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _togglePreview() async {
    final path = _capturedWavPath;
    if (path == null) return;
    try {
      if (_isPlayingPreview) {
        await _previewPlayer.stop();
        if (mounted) setState(() => _isPlayingPreview = false);
        return;
      }
      await _previewPlayer.setFilePath(path);
      if (mounted) setState(() => _isPlayingPreview = true);
      await _previewPlayer.play();
    } catch (_) {
      if (mounted) setState(() => _isPlayingPreview = false);
    }
  }

  Future<void> _saveSample() async {
    final path = _capturedWavPath;
    if (path == null || _busy) return;
    setState(() => _busy = true);
    try {
      await _previewPlayer.stop();
      final saved = await widget.appState.saveVoiceSample(
        profileId: widget.profileId,
        language: widget.language,
        sourceWavPath: path,
      );
      if (!mounted) return;
      Navigator.of(context).pop(saved);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _errorText = 'Error guardando la muestra: $e';
        });
      }
    }
  }

  Future<void> _cancelAndClose() async {
    if (_isRecording) {
      _timer?.cancel();
      try {
        await widget.appState.voiceRecorder.stopRecording();
      } catch (_) {}
    }
    await _previewPlayer.stop();
    if (_capturedWavPath != null) {
      try {
        final f = File(_capturedWavPath!);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final langLabel = widget.language == 'en' ? 'English (EN)' : 'Español (ES)';
    final progress = (_elapsedSec / 12.0).clamp(0.0, 1.0);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.mic_outlined, color: colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Grabar muestra guiada · $langLabel',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cerrar',
                    onPressed: _busy ? null : _cancelAndClose,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Consejos: lugar silencioso · micrófono a ~15 cm · lee de corrido con tu tono natural (6–15s).',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                key: const ValueKey('voice_script_card'),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: _isRecording
                      ? colorScheme.primaryContainer.withValues(alpha: 0.45)
                      : colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: _isRecording
                        ? colorScheme.primary
                        : colorScheme.outlineVariant,
                    width: _isRecording ? 1.8 : 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _isRecording
                          ? 'LEE ESTE TEXTO EN VOZ ALTA AHORA:'
                          : 'TEXTO GUÍA PARA LEER (10–12s):',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _script,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        fontSize: 17,
                        height: 1.55,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              if (_isRecording) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: progress,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 6),
                Text(
                  _elapsedSec < 6
                      ? 'Grabando 00:${_elapsedSec.toString().padLeft(2, '0')} — sigue leyendo hasta completar el texto...'
                      : 'Grabando 00:${_elapsedSec.toString().padLeft(2, '0')} — duración ideal alcanzada ✓',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: _elapsedSec >= 6
                        ? colorScheme.primary
                        : colorScheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (_errorText != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.warning_amber_rounded, color: colorScheme.error),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _errorText!,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colorScheme.onErrorContainer),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_quality != null && _quality!.isAcceptable) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.check_circle,
                            color: colorScheme.primary,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '¡Calidad óptima! ${_quality!.durationSec.toStringAsFixed(1)}s de voz limpia detectada.',
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                      if (_quality!.warningMessage != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          _quality!.warningMessage!,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),
              if (_isRecording)
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: colorScheme.error,
                    foregroundColor: colorScheme.onError,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: _stopAndValidate,
                  icon: const Icon(Icons.stop),
                  label: const Text('Detener y verificar calidad'),
                )
              else if (_quality != null && _quality!.isAcceptable)
                Row(
                  children: [
                    IconButton.outlined(
                      tooltip: _isPlayingPreview ? 'Detener' : 'Escuchar',
                      onPressed: _busy ? null : _togglePreview,
                      icon: Icon(
                        _isPlayingPreview ? Icons.stop : Icons.play_arrow,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _startRecording,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Re-grabar'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _saveSample,
                        icon: const Icon(Icons.check),
                        label: const Text('Guardar voz'),
                      ),
                    ),
                  ],
                )
              else
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: _busy ? null : _startRecording,
                  icon: const Icon(Icons.mic),
                  label: Text(
                    _quality != null
                        ? 'Intentar de nuevo'
                        : 'Empezar a grabar',
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceCloningModelCard extends StatelessWidget {
  const _VoiceCloningModelCard({required this.appState});

  final ReaderAppState appState;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final selected = appState.pocketModelVariant;
    final downloadingKey = appState.downloadingPocketKey;
    final busy = downloadingKey != null;

    return Card(
      key: const ValueKey('voice_cloning_model_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.tune, color: colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Modelo de clonación (reutiliza tu muestra)',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Cambia el modelo ONNX aquí para comparar calidad y velocidad sin volver a grabar tu voz.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<PocketModelVariant>(
              key: ValueKey('pocket_variant_${selected.id}'),
              initialValue: selected,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Modelo activo',
                border: OutlineInputBorder(),
              ),
              items: PocketModelVariant.values
                  .map(
                    (v) => DropdownMenuItem(
                      value: v,
                      child: Text(v.label, overflow: TextOverflow.ellipsis),
                    ),
                  )
                  .toList(),
              onChanged: busy
                  ? null
                  : (v) {
                      if (v != null) appState.setPocketModelVariant(v);
                    },
            ),
            const SizedBox(height: 6),
            Text(
              selected.subtitle,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (busy) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: appState.pocketModelProgress),
              if (appState.pocketModelStatus != null) ...[
                const SizedBox(height: 4),
                Text(
                  appState.pocketModelStatus!,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (selected.isOfficialTarBz2)
                  _ModelPackChip(
                    label: selected.usesInt8Weights
                        ? 'Oficial INT8 (EN)'
                        : 'Oficial FP32 (EN)',
                    ready: appState.pocketModelReady[selected.id] ?? false,
                    busy: busy,
                    onDownload: () => appState.downloadPocketModel(
                      variant: selected,
                      language: 'en',
                    ),
                    onDelete: () => appState.deletePocketModel(
                      variant: selected,
                      language: 'en',
                    ),
                  )
                else ...[
                  _ModelPackChip(
                    label: 'Multilingüe ES',
                    ready: appState.pocketModelReady['haex_es'] ?? false,
                    busy: busy,
                    onDownload: () => appState.downloadPocketModel(
                      variant: PocketModelVariant.haexInt8Multi,
                      language: 'es',
                    ),
                    onDelete: () => appState.deletePocketModel(
                      variant: PocketModelVariant.haexInt8Multi,
                      language: 'es',
                    ),
                  ),
                  _ModelPackChip(
                    label: 'Multilingüe EN',
                    ready: appState.pocketModelReady['haex_en'] ?? false,
                    busy: busy,
                    onDownload: () => appState.downloadPocketModel(
                      variant: PocketModelVariant.haexInt8Multi,
                      language: 'en',
                    ),
                    onDelete: () => appState.deletePocketModel(
                      variant: PocketModelVariant.haexInt8Multi,
                      language: 'en',
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ModelPackChip extends StatelessWidget {
  const _ModelPackChip({
    required this.label,
    required this.ready,
    required this.busy,
    required this.onDownload,
    required this.onDelete,
  });

  final String label;
  final bool ready;
  final bool busy;
  final Future<void> Function() onDownload;
  final Future<void> Function() onDelete;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: busy
          ? null
          : () async {
              try {
                if (ready) {
                  await onDelete();
                } else {
                  await onDownload();
                }
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context)
                    ..clearSnackBars()
                    ..showSnackBar(SnackBar(content: Text('Error: $e')));
                }
              }
            },
      icon: Icon(
        ready ? Icons.check_circle_outline : Icons.download,
        size: 18,
      ),
      label: Text(ready ? '$label ✓ (borrar)' : 'Descargar $label'),
    );
  }
}

class _VoiceProfileCard extends StatelessWidget {
  const _VoiceProfileCard({
    required this.profile,
    required this.busy,
    required this.playingSampleId,
    required this.onRecord,
    required this.onImportWav,
    required this.onPreview,
    required this.onExportSample,
    required this.onDeleteSample,
    required this.onDeleteProfile,
  });

  final VoiceProfileRecord profile;
  final bool busy;
  final String? playingSampleId;
  final ValueChanged<String> onRecord;
  final ValueChanged<String> onImportWav;
  final ValueChanged<VoiceSampleRecord> onPreview;
  final ValueChanged<VoiceSampleRecord> onExportSample;
  final ValueChanged<VoiceSampleRecord> onDeleteSample;
  final VoidCallback onDeleteProfile;

  @override
  Widget build(BuildContext context) {
    final esSample = profile.sampleForLanguage('es');
    final enSample = profile.sampleForLanguage('en');

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.record_voice_over,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    profile.name,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: 'Eliminar perfil',
                  onPressed: busy ? null : onDeleteProfile,
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Puedes grabar una muestra por idioma para mantener tu acento natural en Español e Inglés.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const Divider(height: 20),
            _LanguageSampleRow(
              label: 'Español (ES)',
              sample: esSample,
              busy: busy,
              isPlaying: esSample != null && playingSampleId == esSample.id,
              onRecord: () => onRecord('es'),
              onImportWav: () => onImportWav('es'),
              onPreview: esSample == null ? null : () => onPreview(esSample),
              onExport: esSample == null
                  ? null
                  : () => onExportSample(esSample),
              onDelete: esSample == null
                  ? null
                  : () => onDeleteSample(esSample),
            ),
            const SizedBox(height: 12),
            _LanguageSampleRow(
              label: 'English (EN)',
              sample: enSample,
              busy: busy,
              isPlaying: enSample != null && playingSampleId == enSample.id,
              onRecord: () => onRecord('en'),
              onImportWav: () => onImportWav('en'),
              onPreview: enSample == null ? null : () => onPreview(enSample),
              onExport: enSample == null
                  ? null
                  : () => onExportSample(enSample),
              onDelete: enSample == null
                  ? null
                  : () => onDeleteSample(enSample),
            ),
          ],
        ),
      ),
    );
  }
}

class _LanguageSampleRow extends StatelessWidget {
  const _LanguageSampleRow({
    required this.label,
    required this.sample,
    required this.busy,
    required this.isPlaying,
    required this.onRecord,
    required this.onImportWav,
    required this.onPreview,
    required this.onExport,
    required this.onDelete,
  });

  final String label;
  final VoiceSampleRecord? sample;
  final bool busy;
  final bool isPlaying;
  final VoidCallback onRecord;
  final VoidCallback onImportWav;
  final VoidCallback? onPreview;
  final VoidCallback? onExport;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              sample != null
                  ? Icons.check_circle_outline
                  : Icons.radio_button_unchecked,
              size: 18,
              color: sample != null ? colorScheme.primary : colorScheme.outline,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                sample != null
                    ? '$label • ${sample!.durationSec.toStringAsFixed(1)}s lista'
                    : '$label • Sin muestra',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: busy ? null : onRecord,
              icon: const Icon(Icons.mic_none, size: 18),
              label: Text(sample != null ? 'Re-grabar' : 'Grabar guiado'),
            ),
            OutlinedButton.icon(
              onPressed: busy ? null : onImportWav,
              icon: const Icon(Icons.audio_file_outlined, size: 18),
              label: const Text('Importar WAV'),
            ),
            if (onPreview != null)
              IconButton.outlined(
                tooltip: isPlaying ? 'Detener' : 'Escuchar muestra',
                onPressed: busy ? null : onPreview,
                icon: Icon(isPlaying ? Icons.stop : Icons.play_arrow),
              ),
            if (onExport != null)
              IconButton.outlined(
                tooltip: 'Exportar WAV',
                onPressed: busy ? null : onExport,
                icon: const Icon(Icons.download_outlined, size: 20),
              ),
            if (onDelete != null)
              IconButton(
                tooltip: 'Borrar muestra',
                onPressed: busy ? null : onDelete,
                icon: const Icon(Icons.close, size: 18),
              ),
          ],
        ),
      ],
    );
  }
}
