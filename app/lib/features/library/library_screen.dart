import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../data/models/book_models.dart';
import '../player/player_screen.dart';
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
            actions: [
              IconButton(
                onPressed: () {
                  appState.refreshBooks();
                  appState.refreshActiveOwnedRuntimes();
                },
                icon: const Icon(Icons.refresh),
                tooltip: 'Actualizar',
              ),
            ],
          ),
          body: Column(
            children: [
              if (activeRuntimes.isNotEmpty)
                MaterialBanner(
                  backgroundColor:
                      Theme.of(context).colorScheme.errorContainer,
                  leading: const Icon(Icons.memory),
                  content: Text(
                    'GPU Colab activa (${activeRuntimes.length}). Apágala si no estás convirtiendo para no gastar cuotas.',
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
                                'Sube un PDF y conviértelo a audio 100% offline en tu celular con Kokoro-82M (o usa Google Colab GPU).',
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.all(12),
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

  String _statusLabel(BookStatus status) {
    return switch (status) {
      BookStatus.queued => 'En cola',
      BookStatus.preparing => 'Preparando PDF',
      BookStatus.converting =>
        'Convirtiendo (${book.completedBatches}/${book.totalBatches})',
      BookStatus.ready => 'Listo offline (${book.completedBatches} lotes)',
      BookStatus.paused =>
        'Pausado (${book.completedBatches}/${book.totalBatches})',
      BookStatus.error => 'Error',
    };
  }

  @override
  Widget build(BuildContext context) {
    final canConvert =
        !appState.conversionService.isRunning && book.status != BookStatus.ready;

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    book.title,
                    style: Theme.of(context).textTheme.titleMedium,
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
                    } else if (value == 'delete') {
                      await appState.deleteBook(book);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'settings',
                      child: Text('Configurar lectura'),
                    ),
                    PopupMenuItem(value: 'delete', child: Text('Eliminar')),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${_statusLabel(book.status)} • ${TtsEngineOption.fromId(book.ttsEngine).label} • ${book.language.toUpperCase()}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (book.errorMessage != null) ...[
              const SizedBox(height: 6),
              Text(
                book.errorMessage!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ],
            if (book.totalBatches > 0 && book.status != BookStatus.ready) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: book.progress),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => PlayerScreen(
                          appState: appState,
                          book: book,
                        ),
                      ),
                    );
                  },
                  icon: Icon(
                    book.hasPlayableAudio
                        ? Icons.play_arrow
                        : Icons.menu_book_outlined,
                  ),
                  label: Text(
                    book.hasPlayableAudio ? 'Escuchar' : 'Secciones',
                  ),
                ),
                if (canConvert) const SizedBox(width: 8),
                if (canConvert)
                  OutlinedButton.icon(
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
              ],
            ),
          ],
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
    _selectedVoice = _selectedEngine.normalizeVoiceId(widget.book.voice);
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
        widget.appState.startConversion(updated).catchError((Object e) {
          debugPrint('Conversion error: $e');
        });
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
                    _selectedVoice = v.normalizeVoiceId(_selectedVoice);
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
}
