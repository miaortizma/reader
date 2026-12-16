import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../data/models/book_models.dart';

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.appState,
    required this.book,
  });

  final ReaderAppState appState;
  final BookRecord book;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  List<AudioBatchRecord> _batches = const [];
  bool _loading = true;
  String? _error;
  double _speed = 1.0;
  bool _showSectionsView = false;
  int? _pendingAutoPlayBatchIndex;

  static const _speeds = [0.8, 1.0, 1.25, 1.5, 1.75, 2.0];

  @override
  void initState() {
    super.initState();
    widget.appState.addListener(_onAppStateUpdate);
    _initPlayer();
  }

  @override
  void dispose() {
    widget.appState.removeListener(_onAppStateUpdate);
    super.dispose();
  }

  Future<void> _onAppStateUpdate() async {
    if (!mounted) return;
    final batches = await widget.appState.db.listBatchesForBook(widget.book.id);
    if (!mounted) return;

    final hasPlayable = batches.any((b) => b.isDone);
    if (hasPlayable) {
      if (widget.appState.playerService.currentBookId != widget.book.id) {
        try {
          await widget.appState.playerService.loadBook(widget.book, batches);
        } catch (_) {}
      } else {
        try {
          await widget.appState.playerService.appendNewBatches(batches);
        } catch (_) {}
      }
    }

    if (_pendingAutoPlayBatchIndex != null) {
      final targetIdx = _pendingAutoPlayBatchIndex!;
      final playableIdx = widget.appState.playerService.loadedBatches
          .indexWhere((b) => b.batchIndex == targetIdx);
      if (playableIdx >= 0) {
        _pendingAutoPlayBatchIndex = null;
        await widget.appState.playerService.seekToBatch(playableIdx);
        widget.appState.playerService.player.play();
        if (mounted) {
          setState(() => _showSectionsView = false);
        }
      }
    }

    if (mounted) {
      setState(() => _batches = batches);
    }
  }

  Future<void> _initPlayer() async {
    try {
      var batches = await widget.appState.db.listBatchesForBook(widget.book.id);
      if (batches.isEmpty) {
        batches = await widget.appState.ensureBookOutline(widget.book);
      }
      _batches = batches;
      final hasPlayable = batches.any((b) => b.isDone);
      if (hasPlayable) {
        if (widget.appState.playerService.currentBookId != widget.book.id) {
          await widget.appState.playerService.loadBook(widget.book, batches);
        } else {
          await widget.appState.playerService.appendNewBatches(batches);
        }
      } else {
        _showSectionsView = true;
      }
    } catch (e) {
      _error = e.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _jumpOrGenerateBatch(AudioBatchRecord batch) async {
    if (batch.isDone) {
      final playableIdx = widget.appState.playerService.loadedBatches
          .indexWhere((b) => b.batchIndex == batch.batchIndex);
      if (playableIdx >= 0) {
        await widget.appState.playerService.seekToBatch(playableIdx);
        widget.appState.playerService.player.play();
        setState(() => _showSectionsView = false);
      }
      return;
    }

    if (widget.appState.conversionService.isRunning) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Ya hay una generación en curso. Páusala primero para saltar a otra sección.',
            ),
          ),
        );
      return;
    }

    _pendingAutoPlayBatchIndex = batch.batchIndex;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Generando desde sección ${batch.batchIndex + 1} (${batch.chapterTitle})...',
          ),
        ),
      );

    final latestBook = widget.appState.books.firstWhere(
      (b) => b.id == widget.book.id,
      orElse: () => widget.book,
    );
    widget.appState
        .startConversion(latestBook, startFromBatchIndex: batch.batchIndex)
        .catchError((Object e) {
          if (mounted) {
            ScaffoldMessenger.of(context)
              ..clearSnackBars()
              ..showSnackBar(SnackBar(content: Text('Error: $e')));
          }
        });
  }

  String _formatDuration(Duration d) {
    final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (d.inHours > 0) {
      return '${d.inHours}:$mins:$secs';
    }
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.appState.playerService.player;
    final hasPlayable = _batches.any((b) => b.isDone);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.book.title),
        actions: [
          IconButton(
            tooltip: _showSectionsView ? 'Vista lectura grande' : 'Secciones del PDF',
            onPressed: () =>
                setState(() => _showSectionsView = !_showSectionsView),
            icon: Icon(
              _showSectionsView ? Icons.text_fields : Icons.toc,
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(_error!, textAlign: TextAlign.center),
              ),
            )
          : Column(
              children: [
                if (widget.appState.conversionService.isRunning &&
                    widget.appState.activeProgress != null)
                  Material(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              widget.appState.activeProgress!.stage,
                              style: Theme.of(context).textTheme.bodySmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          TextButton(
                            onPressed: widget.appState.cancelActiveConversion,
                            child: const Text('Pausar'),
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: _showSectionsView || !hasPlayable
                      ? _buildSectionsList(context)
                      : _buildKaraokeReader(context, player),
                ),
                if (hasPlayable) _buildCompactControls(context, player),
              ],
            ),
    );
  }

  Widget _buildKaraokeReader(BuildContext context, AudioPlayer player) {
    final colorScheme = Theme.of(context).colorScheme;
    return StreamBuilder<int?>(
      stream: player.currentIndexStream,
      builder: (context, idxSnap) {
        final idx = idxSnap.data ?? 0;
        final playable = widget.appState.playerService.loadedBatches;
        final current =
            (idx >= 0 && idx < playable.length) ? playable[idx] : null;
        if (current == null) {
          return const Center(child: Text('Selecciona una sección para escuchar.'));
        }

        return StreamBuilder<Duration>(
          stream: player.positionStream,
          builder: (context, posSnap) {
            final posSec = (posSnap.data ?? Duration.zero).inMilliseconds / 1000.0;
            final timings = current.chunkTimings;

            return ListView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
              children: [
                Text(
                  current.chapterTitle,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Sección ${current.batchIndex + 1} de ${_batches.length}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                if (timings.isEmpty)
                  Text(
                    current.fullText.isNotEmpty
                        ? current.fullText
                        : 'Reproduciendo audio...',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontSize: 21,
                      height: 1.55,
                    ),
                  )
                else
                  ...timings.map((chunk) {
                    final isActiveChunk =
                        posSec >= chunk.startSec && posSec <= chunk.endSec + 0.35;
                    final isPastChunk = posSec > chunk.endSec + 0.35;
                    return GestureDetector(
                      onTap: () => player.seek(
                        Duration(milliseconds: (chunk.startSec * 1000).round()),
                      ),
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 14),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: isActiveChunk
                              ? colorScheme.primaryContainer.withAlpha(110)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: _buildHighlightedWords(
                          context,
                          chunk: chunk,
                          posSec: posSec,
                          isActive: isActiveChunk,
                          isPast: isPastChunk,
                        ),
                      ),
                    );
                  }),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildHighlightedWords(
    BuildContext context, {
    required ChunkTiming chunk,
    required double posSec,
    required bool isActive,
    required bool isPast,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final baseStyle = Theme.of(context).textTheme.bodyLarge?.copyWith(
      fontSize: 21,
      height: 1.55,
      color: isPast
          ? colorScheme.onSurface.withAlpha(140)
          : colorScheme.onSurface,
    );

    if (!isActive) {
      return Text(chunk.text, style: baseStyle);
    }

    final words = chunk.text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return Text(chunk.text, style: baseStyle);

    final duration = (chunk.endSec - chunk.startSec).clamp(0.1, 600.0);
    final fraction = ((posSec - chunk.startSec) / duration).clamp(0.0, 0.999);
    final activeWordIdx = (fraction * words.length).floor().clamp(0, words.length - 1);

    return RichText(
      text: TextSpan(
        style: baseStyle,
        children: [
          for (var i = 0; i < words.length; i++) ...[
            TextSpan(
              text: words[i],
              style: i == activeWordIdx
                  ? baseStyle?.copyWith(
                      backgroundColor: colorScheme.primary,
                      color: colorScheme.onPrimary,
                      fontWeight: FontWeight.w700,
                    )
                  : i < activeWordIdx
                  ? baseStyle?.copyWith(fontWeight: FontWeight.w500)
                  : baseStyle,
            ),
            if (i < words.length - 1) const TextSpan(text: ' '),
          ],
        ],
      ),
    );
  }

  Widget _buildSectionsList(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: Row(
            children: [
              const Icon(Icons.touch_app_outlined, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Haz doble toque en cualquier sección para generarla y escucharla al instante.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            itemCount: _batches.length,
            itemBuilder: (context, idx) {
              final batch = _batches[idx];
              return GestureDetector(
                onDoubleTap: () => _jumpOrGenerateBatch(batch),
                child: ListTile(
                  leading: Icon(
                    batch.isDone
                        ? Icons.audiotrack
                        : Icons.bolt_outlined,
                    color: batch.isDone
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  title: Text(
                    '${batch.batchIndex + 1}. ${batch.chapterTitle}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    batch.fullText.isNotEmpty
                        ? batch.fullText
                        : 'Lote ${batch.batchIndex + 1}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: batch.isDone
                      ? Text('${batch.durationSec.round()}s')
                      : const Text('Doble toque'),
                  onTap: batch.isDone
                      ? () => _jumpOrGenerateBatch(batch)
                      : null,
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildCompactControls(BuildContext context, AudioPlayer player) {
    return Material(
      elevation: 4,
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            StreamBuilder<Duration>(
              stream: player.positionStream,
              builder: (context, posSnap) {
                final pos = posSnap.data ?? Duration.zero;
                final total = player.duration ?? Duration.zero;
                final maxMs = total.inMilliseconds > 0
                    ? total.inMilliseconds.toDouble()
                    : 1.0;
                final currentMs =
                    pos.inMilliseconds.clamp(0, maxMs.toInt()).toDouble();
                return Column(
                  children: [
                    Slider(
                      value: currentMs,
                      max: maxMs,
                      onChanged: (v) => player.seek(
                        Duration(milliseconds: v.round()),
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(_formatDuration(pos)),
                        Text(_formatDuration(total)),
                      ],
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton.filledTonal(
                  iconSize: 26,
                  onPressed: () => widget.appState.playerService
                      .skipBy(const Duration(seconds: -15)),
                  icon: const Icon(Icons.replay_10),
                  tooltip: '-15s',
                ),
                const SizedBox(width: 20),
                StreamBuilder<PlayerState>(
                  stream: player.playerStateStream,
                  builder: (context, snap) {
                    final playing = snap.data?.playing ?? false;
                    return IconButton.filled(
                      iconSize: 38,
                      onPressed: () =>
                          widget.appState.playerService.togglePlayPause(),
                      icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                    );
                  },
                ),
                const SizedBox(width: 20),
                IconButton.filledTonal(
                  iconSize: 26,
                  onPressed: () => widget.appState.playerService
                      .skipBy(const Duration(seconds: 15)),
                  icon: const Icon(Icons.forward_10),
                  tooltip: '+15s',
                ),
                const SizedBox(width: 12),
                PopupMenuButton<double>(
                  initialValue: _speed,
                  onSelected: (s) {
                    setState(() => _speed = s);
                    widget.appState.playerService.setSpeed(s);
                  },
                  itemBuilder: (_) => _speeds
                      .map(
                        (s) => PopupMenuItem(value: s, child: Text('${s}x')),
                      )
                      .toList(),
                  child: Chip(label: Text('${_speed}x')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
