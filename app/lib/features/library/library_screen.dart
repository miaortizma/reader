import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../data/models/book_models.dart';
import '../player/player_screen.dart';
import '../settings/voice_profiles_sheet.dart';
import '../upload/upload_sheet.dart';

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key, required this.appState});

  final ReaderAppState appState;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final books = appState.books;
        final activeRuntimes = appState.activeOwnedRuntimes;
        final activeProgress = appState.activeProgress;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Reader — Audiolibros'),
          ),
          body: Column(
            children: [
              if (activeRuntimes.isNotEmpty)
                MaterialBanner(
                  backgroundColor:
                      Theme.of(context).colorScheme.errorContainer,
                  leading: const Icon(Icons.memory),
                  content: Text(
                    'GPU Colab activa (${activeRuntimes.length}). Apágala si no estás convirtiendo.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () async {
                        await appState.shutdownAllOwnedRuntimes();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('GPU de Colab apagada.'),
                            ),
                          );
                        }
                      },
                      child: const Text('Apagar ahora'),
                    ),
                  ],
                ),
              if (!appState.localKokoroReady && !appState.isLoading)
                Card(
                  margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  color: Theme.of(context).colorScheme.primaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.download_for_offline_outlined,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onPrimaryContainer,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                appState.isDownloadingLocalModel
                                    ? (appState.localModelStatus ??
                                        'Descargando voz offline...')
                                    : 'Descarga la voz offline (~132 MB) para escuchar tus PDFs sin internet.',
                                style: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onPrimaryContainer,
                                      fontWeight: FontWeight.w500,
                                    ),
                              ),
                            ),
                          ],
                        ),
                        if (appState.isDownloadingLocalModel) ...[
                          const SizedBox(height: 10),
                          LinearProgressIndicator(
                            value: appState.localModelProgress,
                          ),
                        ] else ...[
                          const SizedBox(height: 10),
                          FilledButton.icon(
                            onPressed: () {
                              appState.downloadLocalKokoroModel().catchError((
                                Object e,
                              ) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('Error descargando voz: $e'),
                                    ),
                                  );
                                }
                              });
                            },
                            icon: const Icon(Icons.download, size: 18),
                            label: const Text('Descargar ahora'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              if (appState.conversionService.isRunning && activeProgress != null)
                Card(
                  margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                activeProgress.stage,
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                            ),
                            TextButton(
                              onPressed: appState.cancelActiveConversion,
                              child: const Text('Pausar'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        LinearProgressIndicator(
                          value: activeProgress.totalBatches > 0
                              ? activeProgress.fraction
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: appState.isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : books.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.menu_book_outlined,
                                size: 64,
                                color: Theme.of(context).colorScheme.outline,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'Tu biblioteca está vacía',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              const SizedBox(height: 6),
                              const Text(
                                'Convierte tus PDFs en audiolibros 100% privados y sin internet.',
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 18),
                              FilledButton.icon(
                                onPressed: () {
                                  showModalBottomSheet<BookRecord>(
                                    context: context,
                                    isScrollControlled: true,
                                    builder: (_) =>
                                        UploadPdfSheet(appState: appState),
                                  );
                                },
                                icon: const Icon(Icons.picture_as_pdf_outlined),
                                label: const Text('Elegir mi primer PDF'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: () async {
                          await appState.refreshBooks();
                          await appState.refreshActiveOwnedRuntimes();
                        },
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                          itemCount: books.length,
                          itemBuilder: (context, index) {
                            final book = books[index];
                            return _BookCard(
                              book: book,
                              appState: appState,
                            );
                          },
                        ),
                      ),
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () {
              showModalBottomSheet<BookRecord>(
                context: context,
                isScrollControlled: true,
                builder: (_) => UploadPdfSheet(appState: appState),
              );
            },
            icon: const Icon(Icons.add),
            label: const Text('Subir PDF'),
          ),
        );
      },
    );
  }
}

class _BookCard extends StatelessWidget {
  const _BookCard({required this.book, required this.appState});

  final BookRecord book;
  final ReaderAppState appState;

  String _readingSubtitle(BookReadingMetrics metrics) {
    final readPct = metrics.bookProgressPercent;
    if (book.status == BookStatus.preparing) {
      return 'Preparando PDF…';
    }
    if (book.status == BookStatus.converting) {
      return readPct > 0
          ? '$readPct% del libro • Generando audio…'
          : 'Generando audio…';
    }
    if (book.status == BookStatus.error) {
      return 'Error • ${book.language.toUpperCase()}';
    }
    if (readPct > 0) {
      return '$readPct% del libro • ${book.language.toUpperCase()}';
    }
    return 'Sin empezar • ${book.language.toUpperCase()}';
  }

  String? _chapterProgressSubtitle(BookReadingMetrics metrics) {
    final chapter = metrics.currentChapter;
    final chapPct = metrics.chapterProgressPercent;
    if (chapter == null || chapPct == null || metrics.bookProgress <= 0) {
      return null;
    }
    return '${chapter.title} • $chapPct% del cap.';
  }

  void _showStatsForNerds(BuildContext context) {
    final readPct = (book.readingProgress * 100).round();
    final convPct = (book.progress * 100).round();
    final engine = TtsEngineOption.fromId(book.ttsEngine);
    final voiceLabel = book.voice.isEmpty ? 'Por defecto' : book.voice;
    final total = book.totalBatches;

    Widget statRow(String label, String value) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 5,
              child: Text(
                label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 6,
              child: Text(
                value,
                textAlign: TextAlign.end,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
    }

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Estadísticas técnicas'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            statRow(
              'Progreso de lectura',
              total > 0
                  ? '$readPct% (Lote ${book.furthestBatchIndex + 1}/$total)'
                  : '$readPct%',
            ),
            statRow(
              'Posición actual',
              total > 0
                  ? 'Lote ${book.lastBatchIndex + 1}/$total'
                  : 'Sin iniciar',
            ),
            statRow(
              'Audio sintetizado',
              total > 0
                  ? '$convPct% (${book.completedBatches}/$total lotes)'
                  : '0%',
            ),
            statRow('Motor TTS', engine.label),
            statRow('Voz', voiceLabel),
            statRow('Idioma', book.language.toUpperCase()),
            statRow('Estado', book.status.name),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  String _initials(String title) {
    final words = title.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return 'R';
    if (words.length == 1) return words.first.substring(0, 1).toUpperCase();
    return '${words[0][0]}${words[1][0]}'.toUpperCase();
  }

  void _openBook(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          appState: appState,
          book: book,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canConvert =
        !appState.conversionService.isRunning && book.status != BookStatus.ready;
    final colorScheme = Theme.of(context).colorScheme;
    final metrics = BookReadingMetrics.compute(book: book);
    final chapterLine = _chapterProgressSubtitle(metrics);

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openBook(context),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 56,
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      _initials(book.title),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: colorScheme.onPrimaryContainer,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          book.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _readingSubtitle(metrics),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (chapterLine != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            chapterLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(color: colorScheme.primary),
                          ),
                        ],
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (value) async {
                      if (value == 'settings') {
                        if (appState.conversionService.isRunning) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Pausa la conversión actual antes de cambiar los ajustes.',
                              ),
                            ),
                          );
                          return;
                        }
                        await showModalBottomSheet<void>(
                          context: context,
                          isScrollControlled: true,
                          builder: (_) => _EditBookSettingsSheet(
                            appState: appState,
                            book: book,
                          ),
                        );
                      } else if (value == 'upgrade_text') {
                        final messenger = ScaffoldMessenger.of(context);
                        messenger
                          ..clearSnackBars()
                          ..showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Actualizando texto y capítulos del libro...',
                              ),
                            ),
                          );
                        try {
                          final res = await appState
                              .reprocessBookWithLatestSlicing(book);
                          if (context.mounted) {
                            messenger
                              ..clearSnackBars()
                              ..showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Listo: ${res.updatedChapters} capítulos actualizados (${res.totalBatches} fragmentos).',
                                  ),
                                ),
                              );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            messenger
                              ..clearSnackBars()
                              ..showSnackBar(
                                SnackBar(
                                  content: Text('Error actualizando texto: $e'),
                                ),
                              );
                          }
                        }
                      } else if (value == 'stats') {
                        _showStatsForNerds(context);
                      } else if (value == 'delete') {
                        final confirm = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('¿Eliminar libro?'),
                            content: Text(
                              'Se eliminará "${book.title}", sus audios generados y tu progreso de lectura.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.of(ctx).pop(false),
                                child: const Text('Cancelar'),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: colorScheme.error,
                                  foregroundColor: colorScheme.onError,
                                ),
                                onPressed: () => Navigator.of(ctx).pop(true),
                                child: const Text('Eliminar'),
                              ),
                            ],
                          ),
                        );
                        if (confirm == true) {
                          await appState.deleteBook(book);
                        }
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'settings',
                        child: Text('Configurar lectura'),
                      ),
                      PopupMenuItem(
                        value: 'upgrade_text',
                        child: Text('Actualizar texto del libro'),
                      ),
                      PopupMenuItem(
                        value: 'stats',
                        child: Text('Estadísticas técnicas'),
                      ),
                      PopupMenuItem(value: 'delete', child: Text('Eliminar')),
                    ],
                  ),
                ],
              ),
              if (book.errorMessage != null) ...[
                const SizedBox(height: 6),
                Text(
                  book.errorMessage!,
                  style: TextStyle(
                    color: colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ],
              if (book.totalBatches > 0 && metrics.bookProgress > 0) ...[
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: metrics.bookProgress,
                  borderRadius: BorderRadius.circular(4),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => _openBook(context),
                      icon: Icon(
                        book.hasPlayableAudio
                            ? Icons.play_arrow
                            : Icons.menu_book_outlined,
                      ),
                      label: Text(
                        book.readingProgress > 0
                            ? 'Continuar'
                            : book.hasPlayableAudio
                            ? 'Escuchar'
                            : 'Abrir',
                      ),
                    ),
                  ),
                  if (canConvert) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          appState.startConversion(book).catchError((Object e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Error: $e')),
                              );
                            }
                          });
                        },
                        icon: const Icon(Icons.bolt),
                        label: Text(
                          book.completedBatches > 0 ? 'Reanudar' : 'Convertir',
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EditBookSettingsSheet extends StatefulWidget {
  const _EditBookSettingsSheet({
    required this.appState,
    required this.book,
  });

  final ReaderAppState appState;
  final BookRecord book;

  @override
  State<_EditBookSettingsSheet> createState() => _EditBookSettingsSheetState();
}

class _EditBookSettingsSheetState extends State<_EditBookSettingsSheet> {
  late TtsEngineOption _selectedEngine;
  late String _selectedLanguage;
  late String _selectedVoice;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _selectedEngine = TtsEngineOption.fromId(widget.book.ttsEngine);
    _selectedLanguage =
        const {'auto', 'es', 'en'}.contains(widget.book.language)
            ? widget.book.language
            : 'auto';
    _selectedVoice = _selectedEngine.supportsVoiceCloning
        ? widget.book.voice
        : _selectedEngine.normalizeVoiceId(widget.book.voice);
  }

  Future<void> _save({required bool startAfter}) async {
    setState(() => _saving = true);
    try {
      final updated = await widget.appState.updateBookSettings(
        widget.book,
        language: _selectedLanguage,
        engine: _selectedEngine,
        voice: _selectedVoice,
      );
      if (!mounted) return;
      Navigator.of(context).pop();
      if (startAfter) {
        unawaited(
          widget.appState
              .startConversion(
                updated,
                startFromBatchIndex: updated.lastBatchIndex,
              )
              .catchError((Object e) {
                debugPrint('Conversion error: $e');
              }),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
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
              'Configurar lectura',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              widget.book.title,
              style: Theme.of(context).textTheme.bodySmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<TtsEngineOption>(
              initialValue: _selectedEngine,
              decoration: const InputDecoration(
                labelText: 'Motor TTS',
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
                      _selectedVoice = readyProfiles.isNotEmpty
                          ? readyProfiles.first.id
                          : '';
                    } else {
                      _selectedVoice = v.normalizeVoiceId(_selectedVoice);
                    }
                  });
                }
              },
            ),
            const SizedBox(height: 6),
            Text(
              _selectedEngine.subtitle,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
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
            if (_selectedEngine.supportsVoiceCloning)
              _buildVoiceProfilePicker(context)
            else
              DropdownButtonFormField<String>(
                key: ValueKey('edit_voice_${_selectedEngine.id}'),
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
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _saving ? null : () => _save(startAfter: false),
                    child: const Text('Guardar'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _saving ? null : () => _save(startAfter: true),
                    icon: const Icon(Icons.bolt),
                    label: const Text('Guardar y convertir'),
                  ),
                ),
              ],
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
      key: ValueKey('edit_clone_${readyProfiles.length}'),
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
                '${profile.name} (${profile.samples.map((s) => s.language.toUpperCase()).join(' · ')})',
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
