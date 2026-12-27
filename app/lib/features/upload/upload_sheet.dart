import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app_state.dart';
import '../../data/models/book_models.dart';
import '../settings/voice_profiles_sheet.dart';

class UploadPdfSheet extends StatefulWidget {
  const UploadPdfSheet({super.key, required this.appState});

  final ReaderAppState appState;

  @override
  State<UploadPdfSheet> createState() => _UploadPdfSheetState();
}

class _UploadPdfSheetState extends State<UploadPdfSheet> {
  final _titleController = TextEditingController();

  File? _selectedFile;
  String? _lastAutoTitle;
  TtsEngineOption _selectedEngine = TtsEngineOption.kokoroLocal;
  String _selectedLanguage = 'auto';
  String _selectedVoice = '';
  bool _startImmediately = true;
  bool _submitting = false;

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _pickPdf() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );
    if (files.isEmpty || files.first.path == null) return;
    final file = File(files.first.path!);
    final autoName = p.basenameWithoutExtension(file.path);
    setState(() {
      _selectedFile = file;
      final currentTitle = _titleController.text.trim();
      if (currentTitle.isEmpty || currentTitle == _lastAutoTitle) {
        _titleController.text = autoName;
      }
      _lastAutoTitle = autoName;
    });
  }

  Future<void> _submit() async {
    final file = _selectedFile;
    if (file == null) return;

    setState(() => _submitting = true);
    try {
      final book = await widget.appState.importPdfBook(
        sourcePdf: file,
        title: _titleController.text,
        language: _selectedLanguage,
        engine: _selectedEngine,
        voice: _selectedVoice,
      );
      if (!mounted) return;
      Navigator.of(context).pop(book);

      if (_startImmediately) {
        // Run asynchronously so the sheet closes immediately and Library shows live progress.
        unawaited(
          widget.appState.startConversion(book).catchError((Object e) {
            debugPrint('Conversion error: $e');
          }),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Nuevo PDF a Audiolibro',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _submitting ? null : _pickPdf,
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: Text(
                _selectedFile == null
                    ? 'Seleccionar archivo PDF'
                    : p.basename(_selectedFile!.path),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'Título del libro',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            if (_selectedEngine.supportsVoiceCloning)
              _buildVoiceProfilePicker(context)
            else
              DropdownButtonFormField<String>(
                key: ValueKey('upload_voice_${_selectedEngine.id}'),
                initialValue: _selectedEngine.normalizeVoiceId(_selectedVoice),
                decoration: const InputDecoration(
                  labelText: 'Voz',
                  border: OutlineInputBorder(),
                ),
                items: _selectedEngine.voices
                    .map(
                      (v) => DropdownMenuItem(
                        value: v.id,
                        child: Text(v.label, overflow: TextOverflow.ellipsis),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _selectedVoice = v);
                },
              ),
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Opciones avanzadas'),
              subtitle: Text(
                '${_selectedEngine.label} • ${_selectedLanguage == 'auto' ? 'Idioma automático' : _selectedLanguage.toUpperCase()}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              children: [
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: _selectedLanguage,
                  decoration: const InputDecoration(
                    labelText: 'Idioma',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'auto',
                      child: Text('Detectar automáticamente'),
                    ),
                    DropdownMenuItem(value: 'es', child: Text('Español')),
                    DropdownMenuItem(value: 'en', child: Text('English')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _selectedLanguage = v);
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<TtsEngineOption>(
                  initialValue: _selectedEngine,
                  decoration: const InputDecoration(
                    labelText: 'Motor de voz',
                    border: OutlineInputBorder(),
                  ),
                  items: TtsEngineOption.values
                      .map(
                        (e) => DropdownMenuItem(
                          value: e,
                          child: Text(e.label),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setState(() {
                        _selectedEngine = v;
                        if (v.supportsVoiceCloning) {
                          final readyProfiles = widget.appState.voiceProfiles
                              .where((p) => p.hasAnySample)
                              .toList();
                          final langMatch = readyProfiles.where(
                            (p) => p.effectiveLanguage == _selectedLanguage,
                          );
                          _selectedVoice = langMatch.isNotEmpty
                              ? langMatch.first.id
                              : (readyProfiles.isNotEmpty
                                  ? readyProfiles.first.id
                                  : '');
                        } else {
                          _selectedVoice = v.normalizeVoiceId(_selectedVoice);
                        }
                      });
                    }
                  },
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _selectedEngine.subtitle,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                _selectedEngine.isLocal
                    ? 'Convertir ahora en tu celular (offline)'
                    : 'Convertir ahora en Colab GPU',
              ),
              value: _startImmediately,
              onChanged: (v) => setState(() => _startImmediately = v),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: (_selectedFile == null || _submitting) ? null : _submit,
              icon: _submitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.graphic_eq),
              label: Text(_startImmediately ? 'Importar y convertir' : 'Solo guardar PDF'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVoiceProfilePicker(BuildContext context) {
    final readyProfiles = widget.appState.voiceProfiles
        .where((p) => p.hasAnySample)
        .toList();
    if (readyProfiles.isEmpty) {
      return OutlinedButton.icon(
        onPressed: () async {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => VoiceProfilesScreen(appState: widget.appState),
            ),
          );
          if (!mounted) return;
          final updated = widget.appState.voiceProfiles
              .where((p) => p.hasAnySample)
              .toList();
          setState(() {
            if (updated.isNotEmpty) _selectedVoice = updated.first.id;
          });
        },
        icon: const Icon(Icons.mic_none),
        label: const Text('Grabar o importar tu voz primero'),
      );
    }

    final currentValue = readyProfiles.any((p) => p.id == _selectedVoice)
        ? _selectedVoice
        : readyProfiles.first.id;

    return DropdownButtonFormField<String>(
      key: ValueKey('upload_clone_${readyProfiles.length}'),
      initialValue: currentValue,
      decoration: const InputDecoration(
        labelText: 'Perfil de voz clonada',
        border: OutlineInputBorder(),
      ),
      items: readyProfiles
          .map(
            (profile) => DropdownMenuItem(
              value: profile.id,
              child: Text(
                '${profile.name} (${profile.effectiveLanguage.toUpperCase()})',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          )
          .toList(),
      onChanged: (v) {
        if (v != null) setState(() => _selectedVoice = v);
      },
    );
  }
}
