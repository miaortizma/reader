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

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  List<AudioBatchRecord> _batches = const [];
  List<TocEntry> _tocEntries = const [];
  bool _loading = true;
  String? _error;
  double _speed = 1.0;
  bool _showSectionsView = false;
  bool _showAllBatches = false;
  String _searchQuery = '';
  final Set<int> _expandedTocIndices = {};
  int? _pendingAutoPlayBatchIndex;
  int? _viewingBatchIndex;
  bool _syncInProgress = false;
  bool _syncPending = false;

  // Bidirectional infinite-scroll state for the continuous karaoke reader.
  final ScrollController _readerScrollController = ScrollController();
  Key _centerKey = UniqueKey();
  int _anchorListIndex = 0;
  bool _autoFollow = true;
  bool _isProgrammaticScroll = false;
  int? _lastAutoScrolledBatchIndex;
  final Map<int, GlobalKey> _batchKeys = {};

  static const _speeds = [0.8, 1.0, 1.25, 1.5, 1.75, 2.0];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.appState.addListener(_onAppStateUpdate);
    _initPlayer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      widget.appState.playerService.saveCheckpointNow();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.appState.playerService.saveCheckpointNow();
    widget.appState.refreshBooks();
    widget.appState.removeListener(_onAppStateUpdate);
    _readerScrollController.dispose();
    super.dispose();
  }

  void _recenterReaderOnBatch(int batchIndex) {
    final listIdx = _batches.indexWhere((b) => b.batchIndex == batchIndex);
    if (listIdx < 0) return;
    _anchorListIndex = listIdx;
    _centerKey = UniqueKey();
    _autoFollow = true;
    _lastAutoScrolledBatchIndex = batchIndex;
    if (_readerScrollController.hasClients) {
      _readerScrollController.jumpTo(0);
    }
  }

  void _scrollToActiveIfNeeded(int activeBatchIndex) {
    if (!_autoFollow || _lastAutoScrolledBatchIndex == activeBatchIndex) return;
    _lastAutoScrolledBatchIndex = activeBatchIndex;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !_autoFollow) return;
      final ctx = _batchKeys[activeBatchIndex]?.currentContext;
      if (ctx != null) {
        _isProgrammaticScroll = true;
        try {
          await Scrollable.ensureVisible(
            ctx,
            alignment: 0.25,
            duration: const Duration(milliseconds: 350),
            curve: Curves.easeOutCubic,
            alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
          );
        } finally {
          _isProgrammaticScroll = false;
        }
      } else {
        setState(() => _recenterReaderOnBatch(activeBatchIndex));
      }
    });
  }

  Future<void> _onAppStateUpdate() async {
    if (!mounted) return;
    if (_syncInProgress) {
      _syncPending = true;
      return;
    }
    _syncInProgress = true;
    try {
      do {
        _syncPending = false;
        if (!mounted) return;
        final batches = await widget.appState.db.listBatchesForBook(
          widget.book.id,
        );
        final latestBook = await widget.appState.db.getBook(widget.book.id);
        if (!mounted) return;

        final hasPlayable = batches.any((b) => b.isDone);
        if (hasPlayable) {
          if (widget.appState.playerService.currentBookId != widget.book.id) {
            try {
              await widget.appState.playerService.loadBook(
                latestBook ?? widget.book,
                batches,
              );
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
            await widget.appState.playerService.player.play();
            if (mounted) {
              setState(() => _showSectionsView = false);
            }
          }
        }

        if (mounted) {
          setState(() {
            _batches = batches;
            if (latestBook != null && latestBook.tocEntries.isNotEmpty) {
              _tocEntries = latestBook.tocEntries;
            }
          });
        }
      } while (_syncPending && mounted);
    } finally {
      _syncInProgress = false;
    }
  }

  Future<void> _initPlayer() async {
    try {
      final freshBook =
          await widget.appState.db.getBook(widget.book.id) ?? widget.book;
      final outline = await widget.appState.ensureBookOutline(freshBook);
      _batches = outline.batches;
      _tocEntries = outline.tocEntries;
      final hasPlayable = _batches.any((b) => b.isDone);
      if (hasPlayable) {
        if (widget.appState.playerService.currentBookId != freshBook.id) {
          await widget.appState.playerService.loadBook(freshBook, _batches);
        } else {
          await widget.appState.playerService.appendNewBatches(_batches);
        }
        final currentIdx = widget.appState.playerService.player.currentIndex ?? 0;
        final loaded = widget.appState.playerService.loadedBatches;
        if (currentIdx >= 0 && currentIdx < loaded.length) {
          _recenterReaderOnBatch(loaded[currentIdx].batchIndex);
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

  Future<void> _jumpOrGenerateBatch(
    AudioBatchRecord batch, {
    bool recenter = true,
  }) async {
    // Immediately open the Reader view so the user can read the text right away
    // even while the first sentence's audio is being generated.
    setState(() {
      _viewingBatchIndex = batch.batchIndex;
      if (recenter || _showSectionsView) {
        _recenterReaderOnBatch(batch.batchIndex);
      } else {
        _autoFollow = true;
        _lastAutoScrolledBatchIndex = batch.batchIndex;
      }
      _showSectionsView = false;
    });

    if (batch.isDone) {
      final playableIdx = widget.appState.playerService.loadedBatches
          .indexWhere((b) => b.batchIndex == batch.batchIndex);
      if (playableIdx >= 0) {
        _pendingAutoPlayBatchIndex = null;
        await widget.appState.playerService.seekToBatch(playableIdx);
        widget.appState.playerService.player.play();
      }
      return;
    }

    _pendingAutoPlayBatchIndex = batch.batchIndex;

    if (widget.appState.conversionService.isRunning) {
      final redirected = widget.appState.conversionService.prioritizeBatch(
        widget.book.id,
        batch.batchIndex,
      );
      if (redirected) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Ya hay otro libro generándose. Páusalo primero para iniciar este.',
            ),
          ),
        );
      return;
    }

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
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 16),
                    Text(
                      'Analizando PDF y creando tabla de contenidos...',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            )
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
                  child: (_showSectionsView || (!hasPlayable && _viewingBatchIndex == null))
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
    if (_batches.isEmpty) {
      return const Center(
        child: Text('Selecciona una sección para empezar a leer y escuchar.'),
      );
    }

    return StreamBuilder<int?>(
      stream: player.currentIndexStream,
      builder: (context, idxSnap) {
        final idx = idxSnap.data ?? 0;
        final playable = widget.appState.playerService.loadedBatches;
        AudioBatchRecord? current;
        var waitingForAudio = false;

        if (_pendingAutoPlayBatchIndex != null) {
          final target = _batchByIndex(_pendingAutoPlayBatchIndex!);
          if (target != null && !target.isDone) {
            current = target;
            waitingForAudio = true;
          }
        }
        final tagged = player.sequenceState.currentSource?.tag;
        if (current == null && tagged is AudioBatchRecord) {
          current = tagged;
        }
        current ??= (idx >= 0 && idx < playable.length) ? playable[idx] : null;
        if (current == null && _viewingBatchIndex != null) {
          current = _batchByIndex(_viewingBatchIndex!);
          waitingForAudio = current != null && !current.isDone;
        }
        current ??= _batches.first;

        final activeBatchIndex = current.batchIndex;
        _scrollToActiveIfNeeded(activeBatchIndex);

        final safeAnchor = _anchorListIndex.clamp(0, _batches.length - 1);
        final beforeCount = safeAnchor;
        final afterCount = _batches.length - safeAnchor;

        Widget buildItemAt(int listIdx) {
          final batch = _batches[listIdx];
          final isChapterStart =
              listIdx == 0 ||
              _batches[listIdx - 1].chapterIndex != batch.chapterIndex;
          final isActive = batch.batchIndex == activeBatchIndex;
          final isPast = batch.batchIndex < activeBatchIndex;
          final itemKey = _batchKeys.putIfAbsent(
            batch.batchIndex,
            () => GlobalKey(),
          );

          return KeyedSubtree(
            key: itemKey,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isChapterStart) ...[
                    SizedBox(height: listIdx == 0 ? 14 : 26),
                    if (listIdx > 0) const Divider(height: 1),
                    if (listIdx > 0) const SizedBox(height: 18),
                    Text(
                      batch.chapterTitle,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (isActive)
                    _buildActiveKaraokeBatch(
                      context,
                      player: player,
                      batch: batch,
                      waitingForAudio: waitingForAudio,
                    )
                  else
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () =>
                          _jumpOrGenerateBatch(batch, recenter: false),
                      child: Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        child: Text(
                          batch.fullText.isNotEmpty
                              ? batch.fullText
                              : 'Fragmento ${batch.batchIndex + 1}',
                          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                            fontSize: 20,
                            height: 1.55,
                            color: isPast
                                ? colorScheme.onSurface.withAlpha(145)
                                : colorScheme.onSurface.withAlpha(205),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        }

        return Stack(
          children: [
            NotificationListener<ScrollStartNotification>(
              onNotification: (notification) {
                // Only disable auto-follow on a genuine human finger drag,
                // never on programmatic Scrollable.ensureVisible animations.
                if (notification.dragDetails != null &&
                    !_isProgrammaticScroll &&
                    _autoFollow) {
                  setState(() => _autoFollow = false);
                }
                return false;
              },
              child: CustomScrollView(
                controller: _readerScrollController,
                center: _centerKey,
                slivers: [
                  if (beforeCount > 0)
                    SliverList.builder(
                      itemCount: beforeCount,
                      itemBuilder: (context, i) =>
                          buildItemAt(safeAnchor - 1 - i),
                    ),
                  SliverList.builder(
                    key: _centerKey,
                    itemCount: afterCount,
                    itemBuilder: (context, i) => buildItemAt(safeAnchor + i),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 96)),
                ],
              ),
            ),
            if (!_autoFollow)
              Positioned(
                right: 16,
                bottom: 16,
                child: FilledButton.tonalIcon(
                  onPressed: () {
                    setState(() => _recenterReaderOnBatch(activeBatchIndex));
                  },
                  icon: const Icon(Icons.my_location, size: 18),
                  label: const Text('Volver al audio'),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildActiveKaraokeBatch(
    BuildContext context, {
    required AudioPlayer player,
    required AudioBatchRecord batch,
    required bool waitingForAudio,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final timings = waitingForAudio ? const <ChunkTiming>[] : batch.chunkTimings;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colorScheme.primaryContainer.withAlpha(110),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.primary.withAlpha(90), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (waitingForAudio) ...[
            Row(
              children: [
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(
                  'Generando audio...',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          if (timings.isEmpty)
            Text(
              batch.fullText.isNotEmpty
                  ? batch.fullText
                  : 'Preparando lectura...',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontSize: 21,
                height: 1.55,
              ),
            )
          else
            StreamBuilder<Duration>(
              stream: player.positionStream,
              builder: (context, posSnap) {
                final posSec =
                    (posSnap.data ?? Duration.zero).inMilliseconds / 1000.0;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < timings.length; i++) ...[
                      GestureDetector(
                        onTap: () => player.seek(
                          Duration(
                            milliseconds: (timings[i].startSec * 1000).round(),
                          ),
                        ),
                        child: _buildHighlightedWords(
                          context,
                          chunk: timings[i],
                          posSec: posSec,
                          isActive:
                              posSec >= timings[i].startSec &&
                              posSec <= timings[i].endSec + 0.35,
                          isPast: posSec > timings[i].endSec + 0.35,
                        ),
                      ),
                      if (i < timings.length - 1) const SizedBox(height: 10),
                    ],
                  ],
                );
              },
            ),
        ],
      ),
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

  String _tocSourceLabel(List<TocEntry> entries) {
    if (entries.isEmpty) return 'Secciones';
    switch (entries.first.source) {
      case 'bookmarks':
        return 'Índice original del PDF';
      case 'headings':
        return 'Títulos detectados del PDF';
      default:
        return 'Secciones por páginas';
    }
  }

  AudioBatchRecord? _batchByIndex(int batchIndex) {
    for (final b in _batches) {
      if (b.batchIndex == batchIndex) return b;
    }
    return null;
  }

  Widget _buildSectionsList(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasToc = _tocEntries.isNotEmpty;
    final useToc = hasToc && !_showAllBatches;
    final query = _searchQuery.trim().toLowerCase();

    final player = widget.appState.playerService.player;
    final playable = widget.appState.playerService.loadedBatches;
    final currentLoadedIdx = player.currentIndex ?? -1;
    final activeBatchIndex =
        (currentLoadedIdx >= 0 && currentLoadedIdx < playable.length)
            ? playable[currentLoadedIdx].batchIndex
            : -1;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: TextField(
            decoration: InputDecoration(
              hintText: 'Buscar capítulo o sección...',
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() => _searchQuery = ''),
                    )
                  : null,
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
            ),
            onChanged: (v) => setState(() => _searchQuery = v),
          ),
        ),
        if (hasToc)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
            child: Row(
              children: [
                Expanded(
                  child: SegmentedButton<bool>(
                    segments: [
                      ButtonSegment<bool>(
                        value: false,
                        icon: const Icon(Icons.menu_book_outlined, size: 16),
                        label: Text('Contenido (${_tocEntries.length})'),
                      ),
                      ButtonSegment<bool>(
                        value: true,
                        icon: const Icon(Icons.view_list_outlined, size: 16),
                        label: Text('Lotes (${_batches.length})'),
                      ),
                    ],
                    selected: {_showAllBatches},
                    onSelectionChanged: (sel) =>
                        setState(() => _showAllBatches = sel.first),
                  ),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Row(
            children: [
              Icon(Icons.auto_awesome_outlined, size: 15, color: colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  useToc
                      ? '${_tocSourceLabel(_tocEntries)} • Toca cualquier capítulo para abrir el lector.'
                      : 'Toca cualquier fragmento para abrir el lector y reproducir en vivo.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: useToc
              ? _buildHierarchicalTocList(context, query, activeBatchIndex)
              : _buildFlatBatchesList(context, query, activeBatchIndex),
        ),
      ],
    );
  }

  Widget _buildHierarchicalTocList(
    BuildContext context,
    String query,
    int activeBatchIndex,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final indexedEntries = <(int, TocEntry)>[
      for (var i = 0; i < _tocEntries.length; i++)
        if (query.isEmpty ||
            _tocEntries[i].title.toLowerCase().contains(query))
          (i, _tocEntries[i]),
    ];

    if (indexedEntries.isEmpty) {
      return const Center(
        child: Text('No se encontraron secciones con esa búsqueda.'),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: indexedEntries.length,
      itemBuilder: (context, idx) {
        final (tocIdx, entry) = indexedEntries[idx];
        final chapterBatches = _batches
            .where(
              (b) =>
                  b.batchIndex >= entry.startBatchIndex &&
                  b.batchIndex <= entry.endBatchIndex,
            )
            .toList();
        final doneCount = chapterBatches.where((b) => b.isDone).length;
        final totalCount = chapterBatches.length;
        final firstBatch =
            _batchByIndex(entry.startBatchIndex) ??
            (chapterBatches.isNotEmpty ? chapterBatches.first : null);
        final isPlayingHere = activeBatchIndex >= entry.startBatchIndex &&
            activeBatchIndex <= entry.endBatchIndex;
        final isExpanded = _expandedTocIndices.contains(tocIdx);
        final indent = (entry.level.clamp(0, 2)) * 16.0;

        return Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(12 + indent, 3, 12, 3),
              child: Material(
                color: isPlayingHere
                    ? colorScheme.primaryContainer.withAlpha(110)
                    : colorScheme.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: isPlayingHere
                      ? BorderSide(color: colorScheme.primary, width: 1.2)
                      : BorderSide.none,
                ),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  contentPadding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
                  leading: Icon(
                    isPlayingHere
                        ? Icons.graphic_eq
                        : (doneCount > 0 && doneCount == totalCount)
                        ? Icons.check_circle
                        : Icons.article_outlined,
                    color: isPlayingHere || doneCount > 0
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                  title: Text(
                    entry.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: entry.level == 0
                          ? FontWeight.w600
                          : FontWeight.w500,
                      fontSize: entry.level == 0 ? 15 : 14,
                    ),
                  ),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Pág. ${entry.pageNumber} • '
                          '${doneCount > 0 ? '$doneCount/$totalCount lotes listos' : '$totalCount ${totalCount == 1 ? 'lote' : 'lotes'}'}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (doneCount > 0 && doneCount < totalCount) ...[
                          const SizedBox(height: 4),
                          LinearProgressIndicator(
                            value: doneCount / totalCount,
                            minHeight: 3,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ],
                      ],
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (firstBatch != null)
                        IconButton(
                          tooltip: firstBatch.isDone
                              ? 'Escuchar sección'
                              : 'Abrir y escuchar desde aquí',
                          icon: Icon(
                            Icons.play_arrow_rounded,
                            color: colorScheme.primary,
                          ),
                          onPressed: () => _jumpOrGenerateBatch(firstBatch),
                        ),
                      if (chapterBatches.length > 1)
                        IconButton(
                          tooltip: isExpanded ? 'Ocultar lotes' : 'Ver lotes',
                          icon: Icon(
                            isExpanded
                                ? Icons.expand_less
                                : Icons.expand_more,
                          ),
                          onPressed: () {
                            setState(() {
                              if (isExpanded) {
                                _expandedTocIndices.remove(tocIdx);
                              } else {
                                _expandedTocIndices.add(tocIdx);
                              }
                            });
                          },
                        ),
                    ],
                  ),
                  onTap: firstBatch == null
                      ? null
                      : () => _jumpOrGenerateBatch(firstBatch),
                ),
              ),
            ),
            if (isExpanded)
              ...chapterBatches.map(
                (batch) => Padding(
                  padding: EdgeInsets.fromLTRB(28 + indent, 0, 12, 2),
                  child: GestureDetector(
                    onDoubleTap: () => _jumpOrGenerateBatch(batch),
                    child: ListTile(
                      dense: true,
                      leading: Icon(
                        batch.batchIndex == activeBatchIndex
                            ? Icons.graphic_eq
                            : batch.isDone
                            ? Icons.audiotrack
                            : Icons.bolt_outlined,
                        size: 18,
                        color: batch.isDone || batch.batchIndex == activeBatchIndex
                            ? colorScheme.primary
                            : null,
                      ),
                      title: Text(
                        'Lote ${batch.batchIndex + 1}',
                        style: const TextStyle(fontWeight: FontWeight.w500),
                      ),
                      subtitle: Text(
                        batch.fullText.isNotEmpty
                            ? batch.fullText
                            : 'Fragmento ${batch.batchIndex + 1}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: batch.isDone
                          ? Text('${batch.durationSec.round()}s')
                          : Icon(
                              Icons.play_arrow_rounded,
                              size: 20,
                              color: colorScheme.primary,
                            ),
                      onTap: () => _jumpOrGenerateBatch(batch),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildFlatBatchesList(
    BuildContext context,
    String query,
    int activeBatchIndex,
  ) {
    final filtered = _batches.where((b) {
      if (query.isEmpty) return true;
      return b.chapterTitle.toLowerCase().contains(query) ||
          b.fullText.toLowerCase().contains(query);
    }).toList();

    if (filtered.isEmpty) {
      return const Center(child: Text('No se encontraron lotes.'));
    }

    return ListView.builder(
      itemCount: filtered.length,
      itemBuilder: (context, idx) {
        final batch = filtered[idx];
        final isActive = batch.batchIndex == activeBatchIndex;
        return GestureDetector(
          onDoubleTap: () => _jumpOrGenerateBatch(batch),
          child: ListTile(
            selected: isActive,
            leading: Icon(
              isActive
                  ? Icons.graphic_eq
                  : batch.isDone
                  ? Icons.audiotrack
                  : Icons.bolt_outlined,
              color: batch.isDone || isActive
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
                : Icon(
                    Icons.play_arrow_rounded,
                    size: 20,
                    color: Theme.of(context).colorScheme.primary,
                  ),
            onTap: () => _jumpOrGenerateBatch(batch),
          ),
        );
      },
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
