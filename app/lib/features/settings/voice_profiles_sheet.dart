import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../data/models/book_models.dart';

/// Private on-device Voice Cloning studio: create voice profiles, record 10s
/// microphone samples or import `.wav` files in Spanish (`ES`) and/or English
/// (`EN`), preview them locally, and delete at any time.
class VoiceProfilesScreen extends StatefulWidget {
  const VoiceProfilesScreen({super.key, required this.appState});

  final ReaderAppState appState;

  @override
  State<VoiceProfilesScreen> createState() => _VoiceProfilesScreenState();
}

class _VoiceProfilesScreenState extends State<VoiceProfilesScreen> {
  static const _samplePrompts = {
    'es':
        'Lee en voz natural: "La lectura transforma nuestras ideas en mundos posibles. Cada página abre una ventana nueva hacia el conocimiento y la imaginación."',
    'en':
        'Read naturally: "Reading turns quiet moments into new worlds of thought. Every chapter carries a rhythm that brings stories and ideas to life."',
  };

  final AudioPlayer _previewPlayer = AudioPlayer();

  String? _recordingProfileId;
  String? _recordingLanguage;
  int _recordingSeconds = 0;
  Timer? _recordingTimer;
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
    _recordingTimer?.cancel();
    unawaited(_playerSub?.cancel());
    unawaited(_previewPlayer.dispose());
    super.dispose();
  }

  bool get _isRecording => _recordingProfileId != null;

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

  Future<void> _startRecording(String profileId, String language) async {
    if (_busy || _isRecording) return;
    setState(() => _busy = true);
    try {
      await _previewPlayer.stop();
      final tempPath = await widget.appState.buildTempRecordingPath(
        profileId,
        language,
      );
      await widget.appState.voiceRecorder.startRecording(tempPath);
      if (!mounted) return;
      setState(() {
        _recordingProfileId = profileId;
        _recordingLanguage = language;
        _recordingSeconds = 0;
        _playingSampleId = null;
      });
      _recordingTimer?.cancel();
      _recordingTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        setState(() => _recordingSeconds++);
        if (_recordingSeconds >= 15) {
          unawaited(_stopAndSaveRecording());
        }
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(content: Text('No se pudo iniciar grabación: $e')),
          );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stopAndSaveRecording() async {
    if (!_isRecording || _busy) return;
    final profileId = _recordingProfileId!;
    final language = _recordingLanguage!;
    _recordingTimer?.cancel();
    _recordingTimer = null;

    setState(() {
      _busy = true;
      _recordingProfileId = null;
      _recordingLanguage = null;
    });

    try {
      final clip = await widget.appState.voiceRecorder.stopRecording();
      if (clip == null) {
        throw const FormatException('No se capturó audio.');
      }
      final saved = await widget.appState.saveVoiceSample(
        profileId: profileId,
        language: language,
        sourceWavPath: clip.path,
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(
                'Muestra ${language.toUpperCase()} guardada (${saved.durationSec.toStringAsFixed(1)}s).',
              ),
            ),
          );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text('Error al guardar voz: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importWavSample(String profileId, String language) async {
    if (_busy || _isRecording) return;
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
          floatingActionButton: _isRecording
              ? null
              : FloatingActionButton.extended(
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
                          '100% privado y offline: tus grabaciones de voz se guardan solo en tu teléfono (sin respaldo en la nube) y Pocket TTS sintetiza tus libros localmente.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_isRecording) ...[
                const SizedBox(height: 12),
                Card(
                  color: colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.mic, color: colorScheme.error),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Grabando ${_recordingLanguage?.toUpperCase() ?? ''} • 00:${_recordingSeconds.toString().padLeft(2, '0')} / 00:15',
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(
                                      color: colorScheme.onErrorContainer,
                                    ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _samplePrompts[_recordingLanguage] ?? '',
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: colorScheme.onErrorContainer,
                                fontStyle: FontStyle.italic,
                              ),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: colorScheme.error,
                            foregroundColor: colorScheme.onError,
                          ),
                          onPressed: _stopAndSaveRecording,
                          icon: const Icon(Icons.stop),
                          label: const Text('Detener y guardar muestra'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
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
                          'Graba 8–12 segundos hablando en Español o Inglés (o importa un archivo WAV) para escuchar cualquier PDF con tu propia voz.',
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
                    busy: _busy || _isRecording,
                    playingSampleId: _playingSampleId,
                    onRecord: (lang) => _startRecording(profile.id, lang),
                    onImportWav: (lang) => _importWavSample(profile.id, lang),
                    onPreview: _togglePreview,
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

class _VoiceProfileCard extends StatelessWidget {
  const _VoiceProfileCard({
    required this.profile,
    required this.busy,
    required this.playingSampleId,
    required this.onRecord,
    required this.onImportWav,
    required this.onPreview,
    required this.onDeleteSample,
    required this.onDeleteProfile,
  });

  final VoiceProfileRecord profile;
  final bool busy;
  final String? playingSampleId;
  final ValueChanged<String> onRecord;
  final ValueChanged<String> onImportWav;
  final ValueChanged<VoiceSampleRecord> onPreview;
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
    required this.onDelete,
  });

  final String label;
  final VoiceSampleRecord? sample;
  final bool busy;
  final bool isPlaying;
  final VoidCallback onRecord;
  final VoidCallback onImportWav;
  final VoidCallback? onPreview;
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
              label: Text(sample != null ? 'Re-grabar' : 'Grabar (10s)'),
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
