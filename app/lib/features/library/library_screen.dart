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
              if (!appState.isLoading && appState.credentials == null)
                Card(
                  margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(
                          Icons.cloud_outlined,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text(
                            'Conecta tu Google Colab para convertir PDFs a audio.',
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: appState.isSigningIn
                              ? null
                              : () async {
                                  try {
                                    await appState.signInWithGoogle();
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context)
                                        ..clearSnackBars()
                                        ..showSnackBar(
                                          const SnackBar(
                                            content: Text(
                                              'Conectado a Google Colab.',
                                            ),
                                          ),
                                        );
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context)
                                        ..clearSnackBars()
                                        ..showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              'No se pudo conectar: $e',
                                            ),
                                          ),
                                        );
                                    }
                                  }
                                },
                          child: appState.isSigningIn
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('Conectar'),
                        ),
                      ],
                    ),
                  ),
                ),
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
                                'Sube un PDF y conviértelo a audio offline usando tu GPU de Google Colab.',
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
                    if (value == 'delete') {
                      await appState.deleteBook(book);
                    }
                  },
                  itemBuilder: (_) => const [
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
                if (book.hasPlayableAudio)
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
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Escuchar'),
                  ),
                if (book.hasPlayableAudio && canConvert)
                  const SizedBox(width: 8),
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
