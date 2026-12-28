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
    var selectedLang = 'es';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Nuevo perfil de voz'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Nombre del perfil',
                  hintText: 'Ej. Mi Voz EN, Narrador ES...',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Idioma del perfil',
                style: Theme.of(ctx).textTheme.labelMedium,
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'es', label: Text('Español (ES)')),
                    ButtonSegment(value: 'en', label: Text('English (EN)')),
                  ],
                  selected: {selectedLang},
                  onSelectionChanged: (vals) {
                    setDialogState(() => selectedLang = vals.first);
                  },
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Cada perfil está vinculado a un solo idioma y usa únicamente modelos compatibles con ese idioma.',
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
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
      ),
    );
    final name = controller.text.trim();
    controller.dispose();
    if (ok != true || name.isEmpty) return;

    try {
      await widget.appState.createVoiceProfile(
        name,
        defaultLanguage: selectedLang,
      );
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
            title: const Text('Estudio de Voz'),
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: _busy ? null : _showCreateProfileDialog,
            icon: const Icon(Icons.add),
            label: const Text('Nuevo perfil'),
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.7),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.verified_user_outlined,
                      size: 20,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '100% local y privado · DSP de estudio automático · 1 idioma por perfil',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (profiles.isEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 36,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Column(
                    children: [
                      CircleAvatar(
                        radius: 32,
                        backgroundColor: colorScheme.primaryContainer,
                        child: Icon(
                          Icons.graphic_eq,
                          size: 32,
                          color: colorScheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Crea tu primer perfil de voz',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Elige Español o Inglés, graba 10 segundos con el guion guiado y escucha tus libros con tu propia voz offline.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: _showCreateProfileDialog,
                        icon: const Icon(Icons.add),
                        label: const Text('Crear perfil de voz'),
                      ),
                    ],
                  ),
                )
              else
                for (final profile in profiles) ...[
                  _VoiceProfileCard(
                    appState: widget.appState,
                    profile: profile,
                    busy: _busy,
                    playingSampleId: _playingSampleId,
                    onChangeModel: (v) =>
                        widget.appState.updateVoiceProfileModel(profile, v),
                    onRecord: () => _openGuidedRecorder(
                      profile.id,
                      profile.effectiveLanguage,
                    ),
                    onImportWav: () => _importWavSample(
                      profile.id,
                      profile.effectiveLanguage,
                    ),
                    onPreview: _togglePreview,
                    onExportSample: (s) => _exportWavSample(profile, s),
                    onDeleteSample: (s) => widget.appState.deleteVoiceSample(s),
                    onDeleteProfile: () => _confirmDeleteProfile(profile),
                  ),
                  const SizedBox(height: 14),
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

class _VoiceProfileCard extends StatelessWidget {
  const _VoiceProfileCard({
    required this.appState,
    required this.profile,
    required this.busy,
    required this.playingSampleId,
    required this.onChangeModel,
    required this.onRecord,
    required this.onImportWav,
    required this.onPreview,
    required this.onExportSample,
    required this.onDeleteSample,
    required this.onDeleteProfile,
  });

  final ReaderAppState appState;
  final VoiceProfileRecord profile;
  final bool busy;
  final String? playingSampleId;
  final ValueChanged<PocketModelVariant> onChangeModel;
  final VoidCallback onRecord;
  final VoidCallback onImportWav;
  final ValueChanged<VoiceSampleRecord> onPreview;
  final ValueChanged<VoiceSampleRecord> onExportSample;
  final ValueChanged<VoiceSampleRecord> onDeleteSample;
  final VoidCallback onDeleteProfile;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final lang = profile.effectiveLanguage;
    final isEn = lang == 'en';
    final sample = profile.primarySample;
    final isPlaying = sample != null && playingSampleId == sample.id;

    final allowedModels = PocketModelVariant.variantsForLanguage(lang);
    final selected = PocketModelVariant.resolveForLanguage(
      profile.modelVariant,
      lang,
    );
    final modelKey = selected == PocketModelVariant.haexInt8Multi
        ? 'haex_$lang'
        : selected.id;
    final modelReady = appState.pocketModelReady[modelKey] ?? false;
    final downloading = appState.downloadingPocketKey != null;
    final isThisDownloading = appState.downloadingPocketKey == modelKey;

    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.75),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header: Avatar + Name + Language & Readiness pills + Overflow Menu
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: colorScheme.primaryContainer,
                  child: Icon(
                    Icons.graphic_eq,
                    size: 20,
                    color: colorScheme.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        profile.name,
                        style: textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _StatusBadge(
                            label: isEn ? 'English · EN' : 'Español · ES',
                            background: colorScheme.secondaryContainer,
                            foreground: colorScheme.onSecondaryContainer,
                          ),
                          _StatusBadge(
                            label: sample != null
                                ? '${sample.durationSec.toStringAsFixed(1)}s lista'
                                : 'Sin muestra',
                            icon: sample != null
                                ? Icons.check_circle_outline
                                : Icons.mic_off_outlined,
                            background: sample != null
                                ? colorScheme.primaryContainer
                                : colorScheme.surfaceContainerHighest,
                            foreground: sample != null
                                ? colorScheme.onPrimaryContainer
                                : colorScheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Opciones del perfil',
                  enabled: !busy,
                  onSelected: (action) {
                    switch (action) {
                      case 'export':
                        if (sample != null) onExportSample(sample);
                        break;
                      case 'delete_sample':
                        if (sample != null) onDeleteSample(sample);
                        break;
                      case 'delete_profile':
                        onDeleteProfile();
                        break;
                    }
                  },
                  itemBuilder: (ctx) => [
                    if (sample != null)
                      const PopupMenuItem(
                        value: 'export',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.download_outlined, size: 20),
                          title: Text('Exportar WAV'),
                        ),
                      ),
                    if (sample != null)
                      const PopupMenuItem(
                        value: 'delete_sample',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.audio_file_outlined, size: 20),
                          title: Text('Borrar muestra'),
                        ),
                      ),
                    PopupMenuItem(
                      value: 'delete_profile',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.delete_outline,
                          size: 20,
                          color: colorScheme.error,
                        ),
                        title: Text(
                          'Eliminar perfil',
                          style: TextStyle(color: colorScheme.error),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),

            const SizedBox(height: 16),

            // Section 1: Voice Sample Controls (single language)
            Text(
              'MUESTRA DE VOZ',
              style: textTheme.labelSmall?.copyWith(
                letterSpacing: 0.8,
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (sample != null)
                  FilledButton.tonalIcon(
                    onPressed: busy ? null : () => onPreview(sample),
                    icon: Icon(
                      isPlaying ? Icons.stop : Icons.play_arrow,
                      size: 18,
                    ),
                    label: Text(isPlaying ? 'Detener' : 'Escuchar'),
                  ),
                if (sample == null)
                  FilledButton.icon(
                    onPressed: busy ? null : onRecord,
                    icon: const Icon(Icons.mic_none, size: 18),
                    label: const Text('Grabar guiado'),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: busy ? null : onRecord,
                    icon: const Icon(Icons.mic_none, size: 18),
                    label: const Text('Re-grabar'),
                  ),
                OutlinedButton.icon(
                  onPressed: busy ? null : onImportWav,
                  icon: const Icon(Icons.audio_file_outlined, size: 18),
                  label: const Text('Importar WAV'),
                ),
              ],
            ),

            const Divider(height: 24),

            // Section 2: Language-scoped Voice-Cloning Model Selector
            Text(
              'MOTOR DE CLONACIÓN (${lang.toUpperCase()})',
              style: textTheme.labelSmall?.copyWith(
                letterSpacing: 0.8,
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<PocketModelVariant>(
              key: ValueKey('profile_model_${profile.id}_${selected.id}'),
              initialValue: selected,
              isExpanded: true,
              decoration: InputDecoration(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
              ),
              items: allowedModels
                  .map(
                    (v) => DropdownMenuItem(
                      value: v,
                      child: Text(v.label, overflow: TextOverflow.ellipsis),
                    ),
                  )
                  .toList(),
              onChanged: (busy || downloading)
                  ? null
                  : (v) {
                      if (v != null) onChangeModel(v);
                    },
            ),
            const SizedBox(height: 6),
            Text(
              selected.subtitle,
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (isThisDownloading) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: appState.pocketModelProgress),
              if (appState.pocketModelStatus != null) ...[
                const SizedBox(height: 4),
                Text(
                  appState.pocketModelStatus!,
                  style: textTheme.bodySmall,
                ),
              ],
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                if (modelReady) ...[
                  _StatusBadge(
                    label: 'Modelo descargado',
                    icon: Icons.offline_pin_outlined,
                    background: colorScheme.primaryContainer.withValues(
                      alpha: 0.65,
                    ),
                    foreground: colorScheme.onPrimaryContainer,
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: downloading
                        ? null
                        : () => appState.deletePocketModel(
                            variant: selected,
                            language: lang,
                          ),
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('Liberar'),
                  ),
                ] else
                  FilledButton.tonalIcon(
                    onPressed: downloading
                        ? null
                        : () async {
                            try {
                              await appState.downloadPocketModel(
                                variant: selected,
                                language: lang,
                              );
                            } catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context)
                                  ..clearSnackBars()
                                  ..showSnackBar(
                                    SnackBar(content: Text('Error: $e')),
                                  );
                              }
                            }
                          },
                    icon: const Icon(Icons.download, size: 18),
                    label: const Text('Descargar modelo'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({
    required this.label,
    required this.background,
    required this.foreground,
    this.icon,
  });

  final String label;
  final Color background;
  final Color foreground;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: foreground),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: foreground,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
