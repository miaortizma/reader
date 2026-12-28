import 'dart:async';
import 'dart:io';

import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/illustrations/illustration_models.dart';
import '../../core/local_tts/local_pdf_processor.dart';
import '../../core/system/wakelock_coordinator.dart';
import '../../data/models/book_models.dart';
import 'pdf_debug_pane.dart';

enum _IndexTab { toc, batches, bookmarks }

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.appState,
    required this.book,
  });

  final ReaderAppState appState;
  final BookRecord book;

  /// Computes the active karaoke word index weighted by word length and
  /// punctuation pauses so long/multi-syllable words and commas/dashes stay
  /// aligned with spoken audio instead of drifting uniformly.
  static int computeActiveKaraokeWordIndex(
    List<String> words,
    double fraction,
  ) {
    if (words.isEmpty) return 0;
    if (words.length == 1) return 0;
    final clamped = fraction.clamp(0.0, 0.9999);

    final weights = <double>[];
    var totalWeight = 0.0;
    for (final raw in words) {
      final letters = raw.replaceAll(RegExp(r'[^A-Za-z0-9ÁÉÍÓÚáéíóúÜüÑñ]'), '');
      var w = letters.length.clamp(2, 24).toDouble();
      if (raw.endsWith('.') ||
          raw.endsWith('!') ||
          raw.endsWith('?') ||
          raw.endsWith('…')) {
        w += 6.0;
      } else if (raw.endsWith(';') ||
          raw.endsWith(':') ||
          raw.endsWith('—') ||
          raw.endsWith('–')) {
        w += 4.5;
      } else if (raw.endsWith(',')) {
        w += 3.5;
      }
      weights.add(w);
      totalWeight += w;
    }

    final target = clamped * totalWeight;
    var acc = 0.0;
    for (var i = 0; i < weights.length; i++) {
      acc += weights[i];
      if (target < acc) return i;
    }
    return words.length - 1;
  }

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  List<AudioBatchRecord> _batches = const [];
  List<AudioBatchRecord>? _wordCacheBatchesRef;
  List<int> _wordCounts = const [];
  List<int> _wordPrefixSums = const [];
  int _totalBookWords = 0;
  List<TocEntry> _tocEntries = const [];
  List<BookmarkRecord> _bookmarks = const [];
  Map<int, BookIllustrationRecord> _illustrationsByBatch = {};
  StreamSubscription<BookIllustrationRecord>? _illustrationSub;
  int? _lastPlannedIllustrationChapter;
  int? _lastJitIllustrationBatch;
  bool _loading = true;
  String? _error;
  double _speed = 1.0;
  double? _dragValueMs;
  bool _focusMode = false;
  bool _debugPdfSplit = false;
  bool _fullPdfKaraoke = false;
  bool _upgradingChapterSlicing = false;
  Timer? _sleepTimer;
  int? _sleepMinutesRemaining;

  double get _fontSize => widget.appState.readerFontSize;
  bool get _useSerif => widget.appState.readerUseSerif;
  bool _showSectionsView = false;
  _IndexTab _indexTab = _IndexTab.toc;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  final Set<int> _expandedTocIndices = {};
  int? _pendingAutoPlayBatchIndex;
  int? _viewingBatchIndex;
  int _furthestBatchIndex = 0;
  bool _syncInProgress = false;
  bool _syncPending = false;

  // Bidirectional infinite-scroll state for the continuous karaoke reader
  // and the Contenido / Fragmentos index views.
  final ScrollController _readerScrollController = ScrollController();
  final ScrollController _tocScrollController = ScrollController();
  final ScrollController _flatScrollController = ScrollController();
  final GlobalKey _readerViewportKey = GlobalKey();
  Key _centerKey = UniqueKey();
  Key _tocCenterKey = UniqueKey();
  Key _flatCenterKey = UniqueKey();
  int _readerAnchorNonce = 0;
  int _tocAnchorNonce = 0;
  int _anchorListIndex = 0;
  bool _autoFollow = true;
  int _programmaticScrollDepth = 0;
  double _humanDragAccumulator = 0.0;
  bool _hadManualDrag = false;
  int? _lastSavedScrollBatchIndex;
  int? _lastAutoScrolledBatchIndex;
  int? _lastAutoScrolledChunkKey;
  Orientation? _lastOrientation;
  final Map<int, GlobalKey> _batchKeys = {};
  final Map<int, GlobalKey> _activeChunkKeys = {};

  static const _speeds = [0.8, 1.0, 1.25, 1.5, 1.75, 2.0];

  @override
  void initState() {
    super.initState();
    _speed = widget.appState.playerService.player.speed;
    WidgetsBinding.instance.addObserver(this);
    widget.appState.addListener(_onAppStateUpdate);
    _illustrationSub = widget.appState.illustrationService.updatesStream.listen(
      (record) {
        if (!mounted || record.bookId != widget.book.id) return;
        setState(() {
          _illustrationsByBatch = {
            ..._illustrationsByBatch,
            record.batchIndex: record,
          };
        });
      },
    );
    _syncReaderWakelock(active: true);
    _initPlayer();
  }

  void _syncReaderWakelock({required bool active}) {
    if (active && widget.appState.keepScreenOnWhileReading) {
      unawaited(WakelockCoordinator.acquire('player_screen'));
    } else {
      unawaited(WakelockCoordinator.release('player_screen'));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _syncReaderWakelock(active: false);
      widget.appState.playerService.saveCheckpointNow();
    } else if (state == AppLifecycleState.resumed && mounted) {
      _syncReaderWakelock(active: true);
      if (_autoFollow) {
        // Screen woke from sleep while audio may have advanced in background:
        // force re-syncing the reader viewport onto the current active batch.
        final activeIdx = _resolveActiveBatchIndex(
          widget.appState.playerService.player,
          null,
        );
        if (activeIdx >= 0) {
          _lastAutoScrolledBatchIndex = null;
          _lastAutoScrolledChunkKey = null;
          _scrollToActiveIfNeeded(activeIdx);
        }
      }
    }
  }

  @override
  void dispose() {
    _syncReaderWakelock(active: false);
    _illustrationSub?.cancel();
    _sleepTimer?.cancel();
    _searchController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    widget.appState.playerService.saveCheckpointNow();
    widget.appState.refreshBooks();
    widget.appState.removeListener(_onAppStateUpdate);
    _readerScrollController.dispose();
    _tocScrollController.dispose();
    _flatScrollController.dispose();
    super.dispose();
  }

  void _setSleepTimer(int? minutes) {
    _sleepTimer?.cancel();
    if (minutes == null) {
      setState(() => _sleepMinutesRemaining = null);
      return;
    }
    setState(() => _sleepMinutesRemaining = minutes);
    _sleepTimer = Timer.periodic(const Duration(minutes: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final next = (_sleepMinutesRemaining ?? 1) - 1;
      if (next <= 0) {
        timer.cancel();
        widget.appState.playerService.player.pause();
        _syncReaderWakelock(active: false);
        setState(() => _sleepMinutesRemaining = null);
      } else {
        setState(() => _sleepMinutesRemaining = next);
      }
    });
  }

  void _showReadingComfortSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final maxHeight = MediaQuery.of(ctx).size.height * 0.82;
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                  Text(
                    'Confort de lectura',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      const Text('Tamaño de texto'),
                      const Spacer(),
                      Text('${_fontSize.round()} pt'),
                    ],
                  ),
                  Slider(
                    value: _fontSize,
                    min: 16,
                    max: 28,
                    divisions: 12,
                    onChanged: (v) {
                      widget.appState.setReaderFontSize(v);
                      setState(() => _lastAutoScrolledBatchIndex = null);
                      setSheetState(() {});
                    },
                  ),
                  const SizedBox(height: 8),
                  const Text('Tipografía'),
                  const SizedBox(height: 8),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('Serif (Libro)')),
                      ButtonSegment(value: false, label: Text('Sans-serif')),
                    ],
                    selected: {_useSerif},
                    onSelectionChanged: (sel) {
                      widget.appState.setReaderUseSerif(sel.first);
                      setState(() => _lastAutoScrolledBatchIndex = null);
                      setSheetState(() {});
                    },
                  ),
                  const SizedBox(height: 12),
                  const Text('Tema de la app'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final option in AppThemeOption.values)
                        ChoiceChip(
                          label: Text(option.label),
                          selected: widget.appState.appTheme == option,
                          onSelected: (_) {
                            widget.appState.setAppTheme(option);
                            setSheetState(() {});
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Mantener pantalla encendida'),
                    subtitle: const Text(
                      'Evita que el teléfono se apague mientras lees.',
                    ),
                    value: widget.appState.keepScreenOnWhileReading,
                    onChanged: (v) {
                      widget.appState.setKeepScreenOnWhileReading(v);
                      _syncReaderWakelock(active: v);
                      setSheetState(() {});
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Ilustraciones del libro (0–3/capítulo)'),
                    subtitle: const Text(
                      'Genera láminas solo después de leer momentos visuales (sin spoilers).',
                    ),
                    value: widget.appState.illustrationsEnabled,
                    onChanged: (v) {
                      widget.appState.setIllustrationsEnabled(v);
                      setSheetState(() {});
                    },
                  ),
                  if (widget.appState.illustrationsEnabled) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final style in IllustrationStyle.values)
                          ChoiceChip(
                            label: Text(style.label),
                            selected:
                                widget.appState.illustrationStyle == style,
                            onSelected: (_) {
                              widget.appState.setIllustrationStyle(style);
                              setSheetState(() {});
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    AnimatedBuilder(
                      animation: widget.appState,
                      builder: (context, _) {
                        if (widget.appState.isDownloadingIllustrationModel) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              LinearProgressIndicator(
                                value:
                                    widget.appState.illustrationModelProgress,
                              ),
                              if (widget.appState.illustrationModelStatus !=
                                  null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  widget.appState.illustrationModelStatus!,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ],
                          );
                        }
                        if (widget.appState.illustrationModelReady) {
                          return Row(
                            children: [
                              Icon(
                                Icons.offline_pin_outlined,
                                size: 18,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                              const SizedBox(width: 6),
                              const Expanded(
                                child: Text(
                                  'Tiny-SD Bookplate listo offline',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              TextButton(
                                onPressed: () =>
                                    widget.appState.deleteIllustrationModel(),
                                child: const Text('Liberar'),
                              ),
                            ],
                          );
                        }
                        return FilledButton.tonalIcon(
                          onPressed: () async {
                            try {
                              await widget.appState.downloadIllustrationModel();
                            } catch (e) {
                              if (ctx.mounted) {
                                ScaffoldMessenger.of(ctx)
                                  ..clearSnackBars()
                                  ..showSnackBar(
                                    SnackBar(content: Text('Error: $e')),
                                  );
                              }
                            }
                          },
                          icon: const Icon(Icons.download, size: 18),
                          label: const Text(
                            'Descargar modelo offline (739 MB)',
                          ),
                        );
                      },
                    ),
                  ],
                  const SizedBox(height: 8),
                  const Text('Temporizador de apagado'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final mins in const [null, 15, 30, 45, 60])
                        ChoiceChip(
                          label: Text(mins == null ? 'Apagado' : '${mins}m'),
                          selected: _sleepMinutesRemaining == mins,
                          onSelected: (_) {
                            _setSleepTimer(mins);
                            setSheetState(() {});
                          },
                        ),
                    ],
                  ),
                ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  int _resolveActiveBatchIndex(AudioPlayer player, int? streamIdx) {
    if (_pendingAutoPlayBatchIndex != null) {
      final target = _batchByIndex(_pendingAutoPlayBatchIndex!);
      if (target != null && !target.isDone) {
        return target.batchIndex;
      }
    }
    final tagged = player.sequenceState.currentSource?.tag;
    if (tagged is AudioBatchRecord) {
      return tagged.batchIndex;
    }
    final playable = widget.appState.playerService.loadedBatches;
    final idx = streamIdx ?? player.currentIndex ?? -1;
    if (idx >= 0 && idx < playable.length) {
      return playable[idx].batchIndex;
    }
    if (_viewingBatchIndex != null) {
      return _viewingBatchIndex!;
    }
    return -1;
  }

  void _setSectionsView(bool show) {
    final activeIdx = _resolveActiveBatchIndex(
      widget.appState.playerService.player,
      null,
    );
    setState(() {
      if (show) {
        _tocAnchorNonce++;
        _tocCenterKey = UniqueKey();
        _flatCenterKey = UniqueKey();
        _showSectionsView = true;
      } else {
        if (activeIdx >= 0) {
          _recenterReaderOnBatch(activeIdx);
        }
        _showSectionsView = false;
      }
    });
  }

  BookmarkRecord? get _autoFurthestBookmark {
    for (final b in _bookmarks) {
      if (b.isAutoFurthest) return b;
    }
    return null;
  }

  BookmarkRecord? get _autoScrollBookmark {
    for (final b in _bookmarks) {
      if (b.isAutoScroll) return b;
    }
    return null;
  }

  void _captureManualScrollBookmark() {
    final vpBox =
        _readerViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (vpBox == null || !vpBox.attached) return;
    final vpTop = vpBox.localToGlobal(Offset.zero).dy;
    final targetY = vpTop + vpBox.size.height * 0.25;

    int? bestBatchIdx;
    var bestDist = double.infinity;
    for (final entry in _batchKeys.entries) {
      final box = entry.value.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final itemTop = box.localToGlobal(Offset.zero).dy;
      final dist = (itemTop - targetY).abs();
      if (dist < bestDist) {
        bestDist = dist;
        bestBatchIdx = entry.key;
      }
    }
    if (bestBatchIdx == null || bestBatchIdx == _lastSavedScrollBatchIndex) {
      return;
    }
    final batch = _batchByIndex(bestBatchIdx);
    if (batch == null) return;
    _lastSavedScrollBatchIndex = bestBatchIdx;
    final now = DateTime.now().toUtc();
    final updatedBm = BookmarkRecord(
      id: BookmarkRecord.autoScrollId(widget.book.id),
      bookId: widget.book.id,
      kind: BookmarkKind.autoScroll,
      batchIndex: batch.batchIndex,
      label: batch.chapterTitle,
      excerpt: batch.fullText,
      createdAt: now,
      updatedAt: now,
    );
    setState(() {
      _bookmarks = [
        ..._bookmarks.where((b) => !b.isAutoScroll),
        updatedBm,
      ];
    });
    unawaited(
      widget.appState.setAutoScrollBookmark(
        widget.book.id,
        batchIndex: batch.batchIndex,
        label: batch.chapterTitle,
        excerpt: batch.fullText,
      ),
    );
  }

  bool _hasManualBookmarkAt(int batchIndex) {
    return _bookmarks.any(
      (b) => b.kind == BookmarkKind.manual && b.batchIndex == batchIndex,
    );
  }

  Future<void> _jumpToBookmark(BookmarkRecord bookmark) async {
    final batch = _batchByIndex(bookmark.batchIndex);
    if (batch == null) return;
    await _jumpOrGenerateBatch(
      batch,
      recenter: true,
      seekPositionMs: bookmark.positionMs,
    );
  }

  Future<void> _toggleManualBookmarkForBatch(
    AudioBatchRecord batch, {
    int positionMs = 0,
  }) async {
    final added = await widget.appState.toggleManualBookmark(
      bookId: widget.book.id,
      batchIndex: batch.batchIndex,
      positionMs: positionMs,
      label: batch.chapterTitle,
      excerpt: batch.fullText,
    );
    final updated = await widget.appState.listBookmarksForBook(widget.book.id);
    if (!mounted) return;
    setState(() => _bookmarks = updated);
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            added ? 'Marcador guardado.' : 'Marcador eliminado.',
          ),
        ),
      );
  }

  Future<void> _setAutomaticBookmarkHere(AudioBatchRecord batch) async {
    await widget.appState.setFurthestBookmark(
      widget.book.id,
      batchIndex: batch.batchIndex,
      positionMs: 0,
      label: batch.chapterTitle,
      excerpt: batch.fullText,
    );
    // Keep playback aligned with the manual override so an older playback
    // checkpoint cannot immediately overwrite the new automatic bookmark.
    if (batch.isDone) {
      final playableIdx = widget.appState.playerService.loadedBatches
          .indexWhere((b) => b.batchIndex == batch.batchIndex);
      if (playableIdx >= 0) {
        await widget.appState.playerService.seekToBatch(playableIdx);
      }
    }
    final updated = await widget.appState.listBookmarksForBook(widget.book.id);
    if (!mounted) return;
    setState(() {
      _furthestBatchIndex = batch.batchIndex;
      _bookmarks = updated;
    });
    final total = _batches.length;
    final pct = total > 0 ? (((batch.batchIndex + 1) / total) * 100).round() : 0;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text('Marca de lectura fijada aquí ($pct% leído).'),
        ),
      );
  }

  bool _chapterHasLegacySlicing(int chapterIndex) {
    return _batches.any(
      (b) =>
          b.chapterIndex == chapterIndex &&
          b.slicingVersion != LocalPdfProcessor.slicingVersion,
    );
  }

  int _countLegacyChapters() {
    final legacy = <int>{};
    for (final b in _batches) {
      if (b.slicingVersion != LocalPdfProcessor.slicingVersion) {
        legacy.add(b.chapterIndex);
      }
    }
    return legacy.length;
  }

  Future<void> _upgradeEntireBookSlicing(AudioBatchRecord? activeBatch) async {
    if (_upgradingChapterSlicing) return;
    final legacyCount = _countLegacyChapters();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Actualizar texto de todo el libro'),
        content: Text(
          'Se reprocesarán $legacyCount capítulo(s) al nuevo corte '
          '(${LocalPdfProcessor.slicingVersion}) con títulos separados, '
          'párrafos limpios y texto completo.\n\n'
          'Se conservará tu posición actual'
          '${activeBatch != null ? ' en "${activeBatch.chapterTitle}"' : ''}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Actualizar todo'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    setState(() => _upgradingChapterSlicing = true);
    try {
      final result = await widget.appState.reprocessBookWithLatestSlicing(
        widget.book,
        anchorChapterIndex: activeBatch?.chapterIndex,
        anchorPageNumber: activeBatch?.pageNumber,
      );
      final refreshedBatches = await widget.appState.db.listBatchesForBook(
        widget.book.id,
      );
      final latestBook = await widget.appState.db.getBook(widget.book.id);
      final refreshedBookmarks = await widget.appState.listBookmarksForBook(
        widget.book.id,
      );
      if (!mounted) return;
      setState(() {
        _batches = refreshedBatches;
        _bookmarks = refreshedBookmarks;
        if (latestBook != null) {
          _furthestBatchIndex = latestBook.furthestBatchIndex;
          if (latestBook.tocEntries.isNotEmpty) {
            _tocEntries = latestBook.tocEntries;
          }
        }
      });
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Libro actualizado: ${result.updatedChapters} capítulos (${result.totalBatches} fragmentos) en ${LocalPdfProcessor.slicingVersion}.',
            ),
          ),
        );
      if (result.resumeBatch != null) {
        await _jumpOrGenerateBatch(result.resumeBatch!, recenter: true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(content: Text('No se pudo actualizar el libro: $e')),
          );
      }
    } finally {
      if (mounted) setState(() => _upgradingChapterSlicing = false);
    }
  }

  Future<void> _upgradeChapterSlicing(int chapterIndex) async {
    if (_upgradingChapterSlicing) return;
    setState(() => _upgradingChapterSlicing = true);
    try {
      final startBatch = await widget.appState
          .reprocessChapterWithLatestSlicing(widget.book, chapterIndex);
      final refreshedBatches = await widget.appState.db.listBatchesForBook(
        widget.book.id,
      );
      final latestBook = await widget.appState.db.getBook(widget.book.id);
      final refreshedBookmarks = await widget.appState.listBookmarksForBook(
        widget.book.id,
      );
      if (!mounted) return;
      setState(() {
        _batches = refreshedBatches;
        _bookmarks = refreshedBookmarks;
        if (latestBook != null) {
          _furthestBatchIndex = latestBook.furthestBatchIndex;
          if (latestBook.tocEntries.isNotEmpty) {
            _tocEntries = latestBook.tocEntries;
          }
        }
      });
      if (startBatch != null) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(
                'Capítulo actualizado al nuevo corte (${LocalPdfProcessor.slicingVersion}). Sintetizando solo este capítulo...',
              ),
            ),
          );
        await _jumpOrGenerateBatch(startBatch, recenter: true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(content: Text('No se pudo actualizar capítulo: $e')),
          );
      }
    } finally {
      if (mounted) setState(() => _upgradingChapterSlicing = false);
    }
  }

  void _showParagraphActionsSheet(
    AudioBatchRecord batch, {
    required bool isActive,
  }) {
    final total = _batches.length;
    final pct = total > 0 ? (((batch.batchIndex + 1) / total) * 100).round() : 0;
    final hasManual = _hasManualBookmarkAt(batch.batchIndex);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.bookmark_added_outlined),
              title: const Text('Fijar mi progreso aquí'),
              subtitle: Text(
                'Actualiza tu marca automática al $pct% (${batch.chapterTitle})',
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                _setAutomaticBookmarkHere(batch);
              },
            ),
            ListTile(
              leading: Icon(
                hasManual ? Icons.bookmark_remove_outlined : Icons.bookmark_add_outlined,
              ),
              title: Text(hasManual ? 'Quitar marcador' : 'Guardar marcador'),
              subtitle: Text(
                hasManual
                    ? 'Elimina el marcador guardado en este fragmento'
                    : 'Guarda este punto en la pestaña Marcadores',
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                _toggleManualBookmarkForBatch(batch);
              },
            ),
            if (!isActive)
              ListTile(
                leading: const Icon(Icons.play_arrow_outlined),
                title: const Text('Escuchar desde aquí'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _jumpOrGenerateBatch(batch, recenter: false);
                },
              ),
            if (_chapterHasLegacySlicing(batch.chapterIndex))
              ListTile(
                leading: const Icon(Icons.auto_fix_high_outlined),
                title: const Text('Actualizar corte de oraciones del capítulo'),
                subtitle: const Text(
                  'Reprocesa solo este capítulo con el nuevo divisor sin tocar el resto del libro',
                ),
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(_upgradeChapterSlicing(batch.chapterIndex));
                },
              ),
          ],
        ),
      ),
    );
  }

  void _recenterReaderOnBatch(int batchIndex) {
    final listIdx = _batches.indexWhere((b) => b.batchIndex == batchIndex);
    if (listIdx < 0) return;
    _anchorListIndex = listIdx;
    _centerKey = UniqueKey();
    _readerAnchorNonce++;
    _autoFollow = true;
    _lastAutoScrolledBatchIndex = batchIndex;
    _lastAutoScrolledChunkKey = null;
  }

  /// Scrolls the reader viewport so the widget identified by [targetKey]
  /// sits comfortably at [targetAlignment] (fraction of viewport height).
  /// Uses RenderBox viewport coordinates rather than `Scrollable.ensureVisible`
  /// so it works identically across BOTH the forward and reverse slivers of a
  /// centered `CustomScrollView`.
  Future<bool> _animateKeyToViewportAlignment(
    GlobalKey? targetKey, {
    double targetAlignment = 0.22,
    bool onlyIfOutsideBand = false,
  }) async {
    if (!mounted || !_readerScrollController.hasClients) return false;
    final viewportBox =
        _readerViewportKey.currentContext?.findRenderObject() as RenderBox?;
    final itemBox = targetKey?.currentContext?.findRenderObject() as RenderBox?;
    if (viewportBox == null ||
        itemBox == null ||
        !viewportBox.attached ||
        !itemBox.attached) {
      return false;
    }

    final viewportTop = viewportBox.localToGlobal(Offset.zero).dy;
    final viewportHeight = viewportBox.size.height;
    if (viewportHeight <= 0) return false;

    final itemTop = itemBox.localToGlobal(Offset.zero).dy - viewportTop;
    final itemBottom = itemTop + itemBox.size.height;

    if (onlyIfOutsideBand &&
        itemTop >= viewportHeight * 0.08 &&
        itemBottom <= viewportHeight * 0.78) {
      return true;
    }

    final desiredTop = viewportHeight * targetAlignment;
    final delta = itemTop - desiredTop;
    final position = _readerScrollController.position;
    final targetOffset = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );

    if ((targetOffset - position.pixels).abs() < 4.0) {
      return true;
    }

    _programmaticScrollDepth++;
    try {
      await _readerScrollController.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    } catch (_) {
      // Ignore interruption if another scroll superseded this animation.
    } finally {
      _programmaticScrollDepth = (_programmaticScrollDepth - 1).clamp(0, 999);
    }
    return true;
  }

  void _scrollToActiveIfNeeded(int activeBatchIndex) {
    if (!_autoFollow || _lastAutoScrolledBatchIndex == activeBatchIndex) return;
    _lastAutoScrolledBatchIndex = activeBatchIndex;
    _lastAutoScrolledChunkKey = null;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !_autoFollow) return;
      final scrolled = await _animateKeyToViewportAlignment(
        _batchKeys[activeBatchIndex],
        targetAlignment: 0.22,
      );
      if (!scrolled && mounted && _autoFollow) {
        setState(() => _recenterReaderOnBatch(activeBatchIndex));
      }
    });
  }

  void _scrollActiveChunkIfNeeded(int batchIndex, int chunkIdx) {
    if (!_autoFollow) return;
    final compositeKey = batchIndex * 10000 + chunkIdx;
    if (_lastAutoScrolledChunkKey == compositeKey) return;
    _lastAutoScrolledChunkKey = compositeKey;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !_autoFollow) return;
      await _animateKeyToViewportAlignment(
        _activeChunkKeys[chunkIdx],
        targetAlignment: 0.28,
        onlyIfOutsideBand: true,
      );
    });
  }

  void _resumeAutoFollowOnBatch(int batchIndex) {
    setState(() {
      _autoFollow = true;
      _lastAutoScrolledBatchIndex = null;
      _lastAutoScrolledChunkKey = null;
    });
    _scrollToActiveIfNeeded(batchIndex);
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
        final bookmarks = await widget.appState.listBookmarksForBook(
          widget.book.id,
        );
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
              setState(() {
                _recenterReaderOnBatch(targetIdx);
                _showSectionsView = false;
              });
            }
          } else if (widget.appState.playerService.player.playing) {
            try {
              await widget.appState.playerService.player.pause();
            } catch (_) {}
          }
        }

        if (mounted) {
          setState(() {
            _batches = batches;
            _bookmarks = bookmarks;
            if (latestBook != null) {
              _furthestBatchIndex = latestBook.furthestBatchIndex;
              if (latestBook.tocEntries.isNotEmpty) {
                _tocEntries = latestBook.tocEntries;
              }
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
      _furthestBatchIndex = freshBook.furthestBatchIndex;
      _bookmarks = await widget.appState.listBookmarksForBook(widget.book.id);
      final savedIllustrations = await widget.appState.db
          .listIllustrationsForBook(widget.book.id);
      _illustrationsByBatch = {
        for (final item in savedIllustrations) item.batchIndex: item,
      };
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
    int seekPositionMs = 0,
  }) async {
    // Immediately open the Reader view so the user can read the text right away
    // even while the first sentence's audio is being generated.
    setState(() {
      _viewingBatchIndex = batch.batchIndex;
      if (recenter || _showSectionsView) {
        _recenterReaderOnBatch(batch.batchIndex);
      } else {
        // Leave _lastAutoScrolledBatchIndex null so _scrollToActiveIfNeeded
        // smoothly scrolls the tapped paragraph into comfortable view.
        _autoFollow = true;
        _lastAutoScrolledBatchIndex = null;
        _lastAutoScrolledChunkKey = null;
      }
      _showSectionsView = false;
    });

    if (batch.isDone) {
      var playableIdx = widget.appState.playerService.loadedBatches
          .indexWhere((b) => b.batchIndex == batch.batchIndex);
      if (playableIdx < 0) {
        // Recover if player playlist wasn't synced yet with newly completed batch.
        if (widget.appState.playerService.currentBookId != widget.book.id) {
          await widget.appState.playerService.loadBook(widget.book, _batches);
        } else {
          await widget.appState.playerService.appendNewBatches(_batches);
        }
        playableIdx = widget.appState.playerService.loadedBatches
            .indexWhere((b) => b.batchIndex == batch.batchIndex);
      }
      if (playableIdx >= 0) {
        _pendingAutoPlayBatchIndex = null;
        await widget.appState.playerService.seekToBatch(
          playableIdx,
          position: Duration(milliseconds: seekPositionMs),
        );
        unawaited(widget.appState.playerService.player.play());
      }
      return;
    }

    // Pause immediately when jumping to an ungenerated batch so stale audio
    // from another section never keeps playing (or advances to a random batch)
    // while waiting for the tapped fragment to finish synthesizing.
    _pendingAutoPlayBatchIndex = batch.batchIndex;
    try {
      await widget.appState.playerService.player.pause();
    } catch (_) {}

    if (widget.appState.conversionService.isRunning) {
      final redirected = widget.appState.conversionService.prioritizeBatch(
        widget.book.id,
        batch.batchIndex,
      );
      if (redirected) return;
      if (!mounted) return;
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
    unawaited(
      widget.appState
          .startConversion(latestBook, startFromBatchIndex: batch.batchIndex)
          .catchError((Object e) {
            if (mounted) {
              ScaffoldMessenger.of(context)
                ..clearSnackBars()
                ..showSnackBar(SnackBar(content: Text('Error: $e')));
            }
          }),
    );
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

    final orientation = MediaQuery.orientationOf(context);
    if (_lastOrientation != null && _lastOrientation != orientation) {
      // Orientation changed (e.g., portrait <-> landscape): force re-aligning
      // the active karaoke batch into the new viewport height.
      _lastAutoScrolledBatchIndex = null;
      _lastAutoScrolledChunkKey = null;
    }
    _lastOrientation = orientation;

    final isLandscape = orientation == Orientation.landscape;
    final showReaderContent =
        !_showSectionsView && (hasPlayable || _viewingBatchIndex != null);
    final hideAppBar = (isLandscape && showReaderContent) ||
        (_focusMode && showReaderContent);

    Widget buildMainContent() {
      if (_loading) {
        return const Center(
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
        );
      }
      if (_error != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(_error!, textAlign: TextAlign.center),
          ),
        );
      }

      if (isLandscape && showReaderContent) {
        return SafeArea(
          child: Row(
            children: [
              Expanded(
                child: _debugPdfSplit
                    ? _buildDebugSplitBody(context, player)
                    : Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 680),
                          child: _buildKaraokeReader(context, player),
                        ),
                      ),
              ),
              const VerticalDivider(width: 1),
              _buildLandscapeSideRail(context, player, hasPlayable),
            ],
          ),
        );
      }

      return Column(
        children: [
          if (widget.appState.conversionService.isRunning &&
              widget.appState.activeProgress != null &&
              !_focusMode)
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
          if (showReaderContent && !_focusMode)
            _buildChapterProgressBar(context, player),
          if (showReaderContent && !_focusMode)
            _buildLegacySlicingBanner(context, player),
          Expanded(
            child: showReaderContent
                ? SafeArea(
                    top: _focusMode,
                    bottom: false,
                    child: _debugPdfSplit
                        ? _buildDebugSplitBody(context, player)
                        : _buildKaraokeReader(context, player),
                  )
                : _buildSectionsList(context),
          ),
          if (hasPlayable)
            _focusMode && showReaderContent
                ? _buildMiniFocusBar(context, player)
                : _buildCompactControls(context, player),
        ],
      );
    }

    return Scaffold(
      appBar: hideAppBar
          ? null
          : AppBar(
              title: Text(widget.book.title),
              actions: [
                if (_sleepMinutesRemaining != null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Chip(
                        visualDensity: VisualDensity.compact,
                        avatar: const Icon(Icons.bedtime_outlined, size: 14),
                        label: Text('${_sleepMinutesRemaining}m'),
                      ),
                    ),
                  ),
                if (showReaderContent) ...[
                  StreamBuilder<int?>(
                    stream: player.currentIndexStream,
                    builder: (context, idxSnap) {
                      final activeIdx = _resolveActiveBatchIndex(
                        player,
                        idxSnap.data,
                      );
                      final isBookmarked =
                          activeIdx >= 0 && _hasManualBookmarkAt(activeIdx);
                      return IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: isBookmarked
                            ? 'Quitar marcador'
                            : 'Guardar marcador',
                        onPressed: () {
                          final batch = activeIdx >= 0
                              ? _batchByIndex(activeIdx)
                              : null;
                          if (batch != null) {
                            _toggleManualBookmarkForBatch(
                              batch,
                              positionMs: player.position.inMilliseconds,
                            );
                          }
                        },
                        icon: Icon(
                          isBookmarked
                              ? Icons.bookmark
                              : Icons.bookmark_border,
                        ),
                      );
                    },
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: _debugPdfSplit
                        ? 'Cerrar vista debug PDF'
                        : 'Comparar con PDF (Debug)',
                    onPressed: () => setState(() {
                      _debugPdfSplit = !_debugPdfSplit;
                      _lastAutoScrolledBatchIndex = null;
                    }),
                    icon: Icon(
                      Icons.compare_outlined,
                      color: _debugPdfSplit
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Pantalla completa',
                    onPressed: () {
                      ScaffoldMessenger.of(context).clearSnackBars();
                      setState(() {
                        _focusMode = true;
                        _lastAutoScrolledBatchIndex = null;
                      });
                    },
                    icon: const Icon(Icons.fullscreen),
                  ),
                ],
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Confort de lectura (Aa)',
                  onPressed: _showReadingComfortSheet,
                  icon: const Icon(Icons.text_fields),
                ),
                TextButton.icon(
                  onPressed: () => _setSectionsView(!_showSectionsView),
                  icon: Icon(
                    _showSectionsView
                        ? Icons.auto_stories_outlined
                        : Icons.toc,
                    size: 18,
                  ),
                  label: Text(_showSectionsView ? 'Lector' : 'Índice'),
                ),
              ],
            ),
      body: buildMainContent(),
    );
  }

  int _resolvePdfPageForBatch(AudioBatchRecord? batch) {
    if (batch == null) return 1;
    final hasRealPageNumbers = _batches.any((b) => b.pageNumber > 1);
    if (batch.pageNumber > 1 || (hasRealPageNumbers && batch.pageNumber > 0)) {
      return batch.pageNumber;
    }
    // Fallback for legacy pre-v0.6.0 books whose batches all defaulted to
    // pageNumber == 1: interpolate from TOC entries so pages still advance.
    for (var i = 0; i < _tocEntries.length; i++) {
      final entry = _tocEntries[i];
      if (batch.batchIndex >= entry.startBatchIndex &&
          batch.batchIndex <= entry.endBatchIndex) {
        final nextPage = i + 1 < _tocEntries.length
            ? _tocEntries[i + 1].pageNumber
            : entry.pageNumber;
        final spanPages = (nextPage - entry.pageNumber).clamp(0, 500);
        final spanBatches = (entry.endBatchIndex - entry.startBatchIndex)
            .clamp(1, 100000);
        final frac = (batch.batchIndex - entry.startBatchIndex) / spanBatches;
        return entry.pageNumber + (frac * spanPages).floor();
      }
    }
    return batch.pageNumber > 0 ? batch.pageNumber : 1;
  }

  static String _normTapToken(String raw) =>
      raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9áéíóúüñ]'), '');

  Future<void> _handlePdfTap(int pageNumber, List<String> contextWords) async {
    if (_batches.isEmpty) return;
    final queryTokens = contextWords
        .map(_normTapToken)
        .where((t) => t.isNotEmpty)
        .toList();

    final onSamePage = _batches
        .where((b) => _resolvePdfPageForBatch(b) == pageNumber)
        .toList();
    // Cross-page sentences can spill from the bottom of pageNumber - 1 onto the
    // top of pageNumber, or start near the bottom of pageNumber with metadata
    // on pageNumber + 1 — always include both edge neighbors in candidates!
    final prevPageBatches = _batches
        .where((b) => _resolvePdfPageForBatch(b) == pageNumber - 1)
        .toList();
    final prevPageTail = prevPageBatches.length > 2
        ? prevPageBatches.sublist(prevPageBatches.length - 2)
        : prevPageBatches;
    final nextPageBatches = _batches
        .where((b) => _resolvePdfPageForBatch(b) == pageNumber + 1)
        .toList();
    final nextPageHead = nextPageBatches.length > 2
        ? nextPageBatches.sublist(0, 2)
        : nextPageBatches;
    final nearPage = _batches
        .where((b) => (_resolvePdfPageForBatch(b) - pageNumber).abs() <= 1)
        .toList();
    final candidates = onSamePage.isNotEmpty
        ? [...prevPageTail, ...onSamePage, ...nextPageHead]
        : (nearPage.isNotEmpty ? nearPage : _batches);

    AudioBatchRecord bestBatch = onSamePage.isNotEmpty
        ? onSamePage.first
        : candidates.first;
    if (queryTokens.isNotEmpty) {
      var bestScore = -1;
      for (final b in candidates) {
        final orderedBatchTokens = b.fullText
            .split(RegExp(r'\s+'))
            .map(_normTapToken)
            .where((t) => t.isNotEmpty)
            .toList();
        if (orderedBatchTokens.isEmpty) continue;
        final batchTokens = orderedBatchTokens.toSet();
        var score = 0;
        for (final qt in queryTokens) {
          if (batchTokens.contains(qt)) {
            score += qt.length >= 4 ? 3 : 1;
          }
        }
        // Contiguous bigram bonus strongly disambiguates cross-page tails from
        // incidental word matches on the same page.
        for (var i = 0; i + 1 < queryTokens.length; i++) {
          final a = queryTokens[i];
          final next = queryTokens[i + 1];
          for (var j = 0; j + 1 < orderedBatchTokens.length; j++) {
            if (orderedBatchTokens[j] == a && orderedBatchTokens[j + 1] == next) {
              score += 5;
              break;
            }
          }
        }
        if (_resolvePdfPageForBatch(b) == pageNumber) {
          score += 1;
        }
        if (score > bestScore) {
          bestScore = score;
          bestBatch = b;
        }
      }
    }

    var seekMs = 0;
    if (bestBatch.chunkTimings.length > 1 && queryTokens.isNotEmpty) {
      var bestChunkScore = -1;
      for (final c in bestBatch.chunkTimings) {
        final chunkTokens = c.text
            .split(RegExp(r'\s+'))
            .map(_normTapToken)
            .where((t) => t.isNotEmpty)
            .toSet();
        var score = 0;
        for (final qt in queryTokens) {
          if (chunkTokens.contains(qt)) score++;
        }
        if (score > bestChunkScore) {
          bestChunkScore = score;
          seekMs = (c.startSec * 1000).round();
        }
      }
    }

    await _jumpOrGenerateBatch(
      bestBatch,
      recenter: false,
      seekPositionMs: seekMs,
    );
  }

  Widget _buildDebugSplitBody(BuildContext context, AudioPlayer player) {
    final pdfPane = StreamBuilder<int?>(
      stream: player.currentIndexStream,
      builder: (context, idxSnap) {
        final activeIdx = _resolveActiveBatchIndex(player, idxSnap.data);
        final resolvedIdx = activeIdx >= 0 ? activeIdx : 0;
        final batch = _batchByIndex(resolvedIdx);
        final pageNumber = _resolvePdfPageForBatch(batch);

        return StreamBuilder<Duration>(
          stream: player.positionStream,
          builder: (context, posSnap) {
            final posSec =
                (posSnap.data ?? player.position).inMilliseconds / 1000.0;
            final spoken = _resolveActiveSpokenWords(batch, posSec);
            return PdfDebugPane(
              pdfPath: widget.book.pdfLocalPath,
              syncedPageNumber: pageNumber,
              activeBatchIndex: resolvedIdx,
              renderer: widget.appState.pdfPageRenderer,
              wordLayoutExtractor: widget.appState.pdfWordLayoutExtractor,
              spokenWords: spoken.words,
              activeWordIndex: spoken.activeWordIdx,
              isFullPdfMode: _fullPdfKaraoke,
              onToggleFullPdfMode: () =>
                  setState(() => _fullPdfKaraoke = !_fullPdfKaraoke),
              onTapPdfPage: (tappedPage, contextWords) =>
                  unawaited(_handlePdfTap(tappedPage, contextWords)),
            );
          },
        );
      },
    );

    if (_fullPdfKaraoke) {
      return pdfPane;
    }

    return Row(
      children: [
        Expanded(child: _buildKaraokeReader(context, player)),
        const VerticalDivider(width: 1),
        Expanded(child: pdfPane),
      ],
    );
  }

  ({List<String> words, int activeWordIdx}) _resolveActiveSpokenWords(
    AudioBatchRecord? batch,
    double posSec,
  ) {
    if (batch == null) return (words: const [], activeWordIdx: 0);
    if (batch.chunkTimings.isNotEmpty) {
      var chosen = batch.chunkTimings.first;
      for (final c in batch.chunkTimings) {
        if (posSec >= c.startSec && posSec <= c.endSec + 0.35) {
          chosen = c;
          break;
        }
        if (posSec > c.endSec) {
          chosen = c;
        }
      }
      final words = chosen.text
          .split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty)
          .toList();
      final dur = (chosen.endSec - chosen.startSec).clamp(0.1, 600.0);
      final frac = ((posSec - chosen.startSec) / dur).clamp(0.0, 0.9999);
      final idx = PlayerScreen.computeActiveKaraokeWordIndex(words, frac);
      return (words: words, activeWordIdx: idx);
    }
    final words = batch.fullText
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    return (words: words, activeWordIdx: 0);
  }

  Widget _buildLegacySlicingBanner(BuildContext context, AudioPlayer player) {
    if (_batches.isEmpty) return const SizedBox.shrink();
    final legacyChapters = _countLegacyChapters();
    if (legacyChapters == 0) return const SizedBox.shrink();
    final colorScheme = Theme.of(context).colorScheme;
    return StreamBuilder<int?>(
      stream: player.currentIndexStream,
      builder: (context, idxSnap) {
        final activeIdx = _resolveActiveBatchIndex(player, idxSnap.data);
        final batch = activeIdx >= 0 ? _batchByIndex(activeIdx) : null;
        final activeIsLegacy =
            batch != null && _chapterHasLegacySlicing(batch.chapterIndex);
        return Material(
          key: const ValueKey('legacy_slicing_banner'),
          color: colorScheme.secondaryContainer.withAlpha(140),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: SizedBox(
              width: double.infinity,
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                spacing: 6,
                runSpacing: 2,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.auto_fix_high_outlined,
                        size: 16,
                        color: colorScheme.onSecondaryContainer,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _upgradingChapterSlicing
                              ? 'Actualizando texto (${LocalPdfProcessor.slicingVersion})...'
                              : '$legacyChapters cap(s) con corte anterior',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSecondaryContainer,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 4,
                    children: [
                      if (activeIsLegacy)
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                          ),
                          onPressed: _upgradingChapterSlicing
                              ? null
                              : () => unawaited(
                                  _upgradeChapterSlicing(batch.chapterIndex),
                                ),
                          child: const Text('Este cap.'),
                        ),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 4,
                          ),
                        ),
                        onPressed: _upgradingChapterSlicing
                            ? null
                            : () => unawaited(_upgradeEntireBookSlicing(batch)),
                        child: const Text('Todo el libro'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildChapterProgressBar(BuildContext context, AudioPlayer player) {
    if (_batches.isEmpty || _tocEntries.isEmpty) return const SizedBox.shrink();
    final colorScheme = Theme.of(context).colorScheme;
    return StreamBuilder<int?>(
      stream: player.currentIndexStream,
      builder: (context, idxSnap) {
        final activeIdx = _resolveActiveBatchIndex(player, idxSnap.data);
        if (activeIdx < 0) return const SizedBox.shrink();
        final metrics = BookReadingMetrics.compute(
          book: widget.book.copyWith(
            lastBatchIndex: activeIdx,
            furthestBatchIndex: _furthestBatchIndex,
            totalBatches: _batches.length,
            tocEntries: _tocEntries,
            lastReadAt: DateTime.now().toUtc(),
          ),
          activeBatchIndex: activeIdx,
          totalBatchesOverride: _batches.length,
          tocEntriesOverride: _tocEntries,
          autoFurthestBookmark: _autoFurthestBookmark,
        );
        final chapter = metrics.currentChapter;
        final chapProg = metrics.chapterProgress;
        if (chapter == null || chapProg == null) return const SizedBox.shrink();

        return Container(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: colorScheme.outlineVariant.withAlpha(110),
              ),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      chapter.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${metrics.chapterProgressPercent}% del cap.',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              LinearProgressIndicator(
                value: chapProg,
                minHeight: 2.5,
                borderRadius: BorderRadius.circular(2),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLandscapeSideRail(
    BuildContext context,
    AudioPlayer player,
    bool hasPlayable,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      width: 92,
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Volver',
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(Icons.arrow_back),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  iconSize: 20,
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Confort (Aa)',
                  onPressed: _showReadingComfortSheet,
                  icon: const Icon(Icons.text_fields),
                ),
                IconButton(
                  iconSize: 20,
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Índice',
                  onPressed: () => _setSectionsView(true),
                  icon: const Icon(Icons.toc),
                ),
              ],
            ),
            IconButton(
              iconSize: 20,
              visualDensity: VisualDensity.compact,
              tooltip: _debugPdfSplit
                  ? 'Cerrar vista debug PDF'
                  : 'Comparar con PDF (Debug)',
              onPressed: () => setState(() {
                _debugPdfSplit = !_debugPdfSplit;
                _lastAutoScrolledBatchIndex = null;
              }),
              icon: Icon(
                Icons.compare_outlined,
                color: _debugPdfSplit ? colorScheme.primary : null,
              ),
            ),
            if (hasPlayable) ...[
              const Divider(height: 12),
              IconButton.filledTonal(
                iconSize: 20,
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  setState(() {
                    _autoFollow = true;
                    _lastAutoScrolledBatchIndex = null;
                  });
                  widget.appState.playerService
                      .skipBy(const Duration(seconds: -10));
                },
                icon: const Icon(Icons.replay_10),
                tooltip: '-10s',
              ),
              const SizedBox(height: 6),
              StreamBuilder<PlayerState>(
                stream: player.playerStateStream,
                builder: (context, snap) {
                  final playing = snap.data?.playing ?? false;
                  return IconButton.filled(
                    iconSize: 30,
                    onPressed: () =>
                        widget.appState.playerService.togglePlayPause(),
                    icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                  );
                },
              ),
              const SizedBox(height: 6),
              IconButton.filledTonal(
                iconSize: 20,
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  setState(() {
                    _autoFollow = true;
                    _lastAutoScrolledBatchIndex = null;
                  });
                  widget.appState.playerService
                      .skipBy(const Duration(seconds: 10));
                },
                icon: const Icon(Icons.forward_10),
                tooltip: '+10s',
              ),
              const SizedBox(height: 6),
              PopupMenuButton<double>(
                tooltip: 'Velocidad',
                initialValue: _speed,
                onSelected: (s) {
                  setState(() => _speed = s);
                  widget.appState.playerService.setSpeed(s);
                },
                itemBuilder: (_) => _speeds
                    .map((s) => PopupMenuItem(value: s, child: Text('${s}x')))
                    .toList(),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${_speed}x',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSecondaryContainer,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMiniFocusBar(BuildContext context, AudioPlayer player) {
    return Material(
      elevation: 2,
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Salir de pantalla completa',
                onPressed: () => setState(() {
                  _focusMode = false;
                  _lastAutoScrolledBatchIndex = null;
                }),
                icon: const Icon(Icons.fullscreen_exit),
              ),
              IconButton(
                tooltip: '-10s',
                onPressed: () {
                  setState(() {
                    _autoFollow = true;
                    _lastAutoScrolledBatchIndex = null;
                  });
                  widget.appState.playerService
                      .skipBy(const Duration(seconds: -10));
                },
                icon: const Icon(Icons.replay_10),
              ),
              StreamBuilder<PlayerState>(
                stream: player.playerStateStream,
                builder: (context, snap) {
                  final playing = snap.data?.playing ?? false;
                  return IconButton.filled(
                    onPressed: () =>
                        widget.appState.playerService.togglePlayPause(),
                    icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                  );
                },
              ),
              IconButton(
                tooltip: '+10s',
                onPressed: () {
                  setState(() {
                    _autoFollow = true;
                    _lastAutoScrolledBatchIndex = null;
                  });
                  widget.appState.playerService
                      .skipBy(const Duration(seconds: 10));
                },
                icon: const Icon(Icons.forward_10),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Confort (Aa)',
                onPressed: _showReadingComfortSheet,
                icon: const Icon(Icons.text_fields),
              ),
            ],
          ),
        ),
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
        if (activeBatchIndex > _furthestBatchIndex) {
          _furthestBatchIndex = activeBatchIndex;
        }
        _scrollToActiveIfNeeded(activeBatchIndex);
        _scheduleChapterIllustrationsIfNeeded(current);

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
                    GestureDetector(
                      onLongPress: () =>
                          _showParagraphActionsSheet(batch, isActive: true),
                      child: _buildActiveKaraokeBatch(
                        context,
                        player: player,
                        batch: batch,
                        waitingForAudio: waitingForAudio,
                      ),
                    )
                  else
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () =>
                          _jumpOrGenerateBatch(batch, recenter: false),
                      onLongPress: () =>
                          _showParagraphActionsSheet(batch, isActive: false),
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
                            fontSize: _fontSize,
                            fontFamily: _useSerif ? 'serif' : null,
                            height: 1.6,
                            color: _readerTextColor(
                              context,
                              alpha: isPast ? 145 : 210,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (widget.appState.illustrationsEnabled)
                    ..._buildInlineBookplateIfReady(
                      context,
                      batch: batch,
                      completedBoundary: _furthestBatchIndex > activeBatchIndex
                          ? _furthestBatchIndex
                          : activeBatchIndex,
                    ),
                ],
              ),
            ),
          );
        }

        return Stack(
          key: _readerViewportKey,
          children: [
            NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification is ScrollStartNotification) {
                  _humanDragAccumulator = 0.0;
                  _hadManualDrag = false;
                } else if (notification is ScrollUpdateNotification) {
                  // Only pause auto-follow after an intentional human finger
                  // drag (> 48px), never on programmatic animations or tiny
                  // accidental taps/brushes on the touchscreen.
                  if (notification.dragDetails != null &&
                      _programmaticScrollDepth == 0) {
                    _humanDragAccumulator +=
                        (notification.scrollDelta ?? 0.0).abs();
                    if (_humanDragAccumulator > 48.0) {
                      _hadManualDrag = true;
                      if (_autoFollow) {
                        setState(() => _autoFollow = false);
                      }
                    }
                  }
                } else if (notification is ScrollEndNotification &&
                    _hadManualDrag &&
                    _programmaticScrollDepth == 0) {
                  _hadManualDrag = false;
                  _captureManualScrollBookmark();
                }
                return false;
              },
              child: CustomScrollView(
                key: ValueKey('reader_scroll_$_readerAnchorNonce'),
                controller: _readerScrollController,
                center: _centerKey,
                anchor: beforeCount > 0 ? 0.22 : 0.0,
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
                  const SliverToBoxAdapter(child: SizedBox(height: 160)),
                ],
              ),
            ),
            if (_furthestBatchIndex.clamp(0, _batches.length - 1) >
                    activeBatchIndex + 2 ||
                !_autoFollow)
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (_furthestBatchIndex.clamp(0, _batches.length - 1) >
                        activeBatchIndex + 2)
                      FilledButton.tonalIcon(
                        key: const ValueKey('btn_return_to_mark'),
                        onPressed: () {
                          final targetIdx = _furthestBatchIndex.clamp(
                            0,
                            _batches.length - 1,
                          );
                          if (targetIdx <= activeBatchIndex) return;
                          final existingBm = _autoFurthestBookmark;
                          final targetPosMs =
                              (existingBm != null &&
                                  existingBm.batchIndex == targetIdx)
                              ? existingBm.positionMs
                              : 0;
                          final autoBm = BookmarkRecord(
                            id: BookmarkRecord.autoFurthestId(widget.book.id),
                            bookId: widget.book.id,
                            kind: BookmarkKind.autoFurthest,
                            batchIndex: targetIdx,
                            positionMs: targetPosMs,
                            createdAt: DateTime.now().toUtc(),
                            updatedAt: DateTime.now().toUtc(),
                          );
                          _jumpToBookmark(autoBm);
                        },
                        icon: const Icon(Icons.bookmark, size: 18),
                        label: Text(
                          'Volver a tu marca (${_batches.isNotEmpty ? (((_furthestBatchIndex.clamp(0, _batches.length - 1) + 1) / _batches.length) * 100).round() : 0}%)',
                        ),
                      ),
                    if (!_autoFollow)
                      FilledButton.tonalIcon(
                        key: const ValueKey('btn_return_to_audio'),
                        onPressed: () =>
                            _resumeAutoFollowOnBatch(activeBatchIndex),
                        icon: const Icon(Icons.my_location, size: 18),
                        label: const Text('Volver al audio'),
                      ),
                  ],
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
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colorScheme.primary.withAlpha(125),
          width: 1.2,
        ),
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
                fontSize: _fontSize + 1,
                fontFamily: _useSerif ? 'serif' : null,
                height: 1.6,
                color: _readerTextColor(context),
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
                      Builder(
                        builder: (context) {
                          final isChunkActive =
                              posSec >= timings[i].startSec &&
                              posSec <= timings[i].endSec + 0.35;
                          if (isChunkActive && timings.length > 1) {
                            _scrollActiveChunkIfNeeded(batch.batchIndex, i);
                          }
                          final chunkKey = _activeChunkKeys.putIfAbsent(
                            i,
                            () => GlobalKey(),
                          );
                          return KeyedSubtree(
                            key: chunkKey,
                            child: GestureDetector(
                              onTap: () => player.seek(
                                Duration(
                                  milliseconds:
                                      (timings[i].startSec * 1000).round(),
                                ),
                              ),
                              child: _buildHighlightedWords(
                                context,
                                chunk: timings[i],
                                posSec: posSec,
                                isActive: isChunkActive,
                                isPast: posSec > timings[i].endSec + 0.35,
                              ),
                            ),
                          );
                        },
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

  Color _readerTextColor(BuildContext context, {int alpha = 255}) {
    return Theme.of(context).colorScheme.onSurface.withAlpha(alpha);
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
      fontSize: _fontSize + 1,
      fontFamily: _useSerif ? 'serif' : null,
      height: 1.6,
      fontWeight: FontWeight.w400,
      color: _readerTextColor(context, alpha: isPast ? 140 : 255),
    );

    if (!isActive) {
      return Text(chunk.text, style: baseStyle);
    }

    final words = chunk.text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return Text(chunk.text, style: baseStyle);

    final duration = (chunk.endSec - chunk.startSec).clamp(0.1, 600.0);
    final fraction = ((posSec - chunk.startSec) / duration).clamp(0.0, 0.9999);
    final activeWordIdx = PlayerScreen.computeActiveKaraokeWordIndex(
      words,
      fraction,
    );

    // Keep FontWeight constant across all spans to eliminate horizontal jitter.
    return RichText(
      text: TextSpan(
        style: baseStyle,
        children: [
          for (var i = 0; i < words.length; i++) ...[
            TextSpan(
              text: words[i],
              style: i == activeWordIdx
                  ? baseStyle?.copyWith(
                      backgroundColor: colorScheme.primaryContainer,
                      color: colorScheme.onPrimaryContainer,
                      decoration: TextDecoration.underline,
                      decorationColor: colorScheme.primary,
                      decorationThickness: 1.8,
                    )
                  : i < activeWordIdx
                  ? baseStyle?.copyWith(
                      color: _readerTextColor(context, alpha: 185),
                    )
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
    final effectiveTab = (!hasToc && _indexTab == _IndexTab.toc)
        ? _IndexTab.batches
        : _indexTab;
    final query = _searchQuery.trim().toLowerCase();
    final player = widget.appState.playerService.player;

    return StreamBuilder<int?>(
      stream: player.currentIndexStream,
      builder: (context, idxSnap) {
        final activeBatchIndex = _resolveActiveBatchIndex(player, idxSnap.data);

        return Column(
          children: [
            if (effectiveTab != _IndexTab.bookmarks)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                child: TextField(
                  controller: _searchController,
                  decoration: InputDecoration(
                    hintText: 'Buscar capítulo o sección...',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _searchQuery = '');
                            },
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
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Row(
                children: [
                  Expanded(
                    child: SegmentedButton<_IndexTab>(
                      showSelectedIcon: false,
                      segments: [
                        if (hasToc)
                          const ButtonSegment<_IndexTab>(
                            value: _IndexTab.toc,
                            label: Text('Contenido'),
                          ),
                        const ButtonSegment<_IndexTab>(
                          value: _IndexTab.batches,
                          label: Text('Fragmentos'),
                        ),
                        const ButtonSegment<_IndexTab>(
                          value: _IndexTab.bookmarks,
                          label: Text('Marcadores'),
                        ),
                      ],
                      selected: {effectiveTab},
                      onSelectionChanged: (sel) => setState(() {
                        _indexTab = sel.first;
                        _tocAnchorNonce++;
                        _tocCenterKey = UniqueKey();
                        _flatCenterKey = UniqueKey();
                      }),
                    ),
                  ),
                ],
              ),
            ),
            if (effectiveTab != _IndexTab.bookmarks)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 12, 6),
                child: Row(
                  children: [
                    Icon(
                      Icons.auto_awesome_outlined,
                      size: 15,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        effectiveTab == _IndexTab.toc
                            ? '${_tocSourceLabel(_tocEntries)} • Mantén pulsado para fijar progreso.'
                            : 'Toca cualquier fragmento para abrir el lector y reproducir en vivo.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    if (activeBatchIndex >= 0 && query.isEmpty)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Ir al progreso actual',
                        icon: const Icon(Icons.my_location, size: 18),
                        onPressed: () => setState(() {
                          _tocAnchorNonce++;
                          _tocCenterKey = UniqueKey();
                          _flatCenterKey = UniqueKey();
                        }),
                      ),
                  ],
                ),
              ),
            const Divider(height: 1),
            Expanded(
              child: switch (effectiveTab) {
                _IndexTab.toc => _buildHierarchicalTocList(
                  context,
                  query,
                  activeBatchIndex,
                ),
                _IndexTab.batches => _buildFlatBatchesList(
                  context,
                  query,
                  activeBatchIndex,
                ),
                _IndexTab.bookmarks => _buildBookmarksList(
                  context,
                  activeBatchIndex,
                ),
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildBookmarksList(BuildContext context, int activeBatchIndex) {
    final colorScheme = Theme.of(context).colorScheme;
    final autoBm =
        _autoFurthestBookmark ??
        (_furthestBatchIndex > 0
            ? BookmarkRecord(
                id: BookmarkRecord.autoFurthestId(widget.book.id),
                bookId: widget.book.id,
                kind: BookmarkKind.autoFurthest,
                batchIndex: _furthestBatchIndex,
                label: _batchByIndex(_furthestBatchIndex)?.chapterTitle ?? '',
                excerpt: _batchByIndex(_furthestBatchIndex)?.fullText ?? '',
                createdAt: DateTime.now().toUtc(),
                updatedAt: DateTime.now().toUtc(),
              )
            : null);
    final autoScrollBm = _autoScrollBookmark;
    final manualBookmarks =
        _bookmarks.where((b) => b.kind == BookmarkKind.manual).toList();

    if (autoBm == null && autoScrollBm == null && manualBookmarks.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Aún no tienes marcadores. Toca el ícono de marcador en el lector o mantén pulsado cualquier párrafo para guardar uno.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    String percentFor(int batchIdx) {
      if (_batches.isEmpty) return '0%';
      return '${(((batchIdx + 1) / _batches.length) * 100).round()}%';
    }

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (autoBm != null || autoScrollBm != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 2, 4, 6),
            child: Text(
              'Progreso automático',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (autoBm != null)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(Icons.bookmark, color: colorScheme.primary),
                title: Text(
                  autoBm.label.isNotEmpty
                      ? '${autoBm.label} • ${percentFor(autoBm.batchIndex)}'
                      : 'Tu punto más lejano • ${percentFor(autoBm.batchIndex)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: autoBm.excerpt.isNotEmpty
                    ? Text(
                        autoBm.excerpt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      )
                    : null,
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _jumpToBookmark(autoBm),
              ),
            ),
          if (autoScrollBm != null)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(Icons.history, color: colorScheme.secondary),
                title: Text(
                  'Último scroll manual • ${percentFor(autoScrollBm.batchIndex)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  autoScrollBm.excerpt.isNotEmpty
                      ? autoScrollBm.excerpt
                      : autoScrollBm.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _jumpToBookmark(autoScrollBm),
              ),
            ),
          const SizedBox(height: 8),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 2, 4, 6),
          child: Text(
            'Marcadores guardados (${manualBookmarks.length})',
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (manualBookmarks.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              'Toca el ícono de marcador en la barra superior mientras lees para guardar pasajes importantes.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          )
        else
          for (final bm in manualBookmarks)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(
                  Icons.bookmark_outline,
                  color: bm.batchIndex == activeBatchIndex
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                ),
                title: Text(
                  bm.label.isNotEmpty
                      ? '${bm.label} • ${percentFor(bm.batchIndex)}'
                      : 'Marcador • ${percentFor(bm.batchIndex)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: bm.excerpt.isNotEmpty
                    ? Text(
                        bm.excerpt,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      )
                    : null,
                trailing: IconButton(
                  tooltip: 'Eliminar marcador',
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: () async {
                    await widget.appState.deleteBookmark(bm.id);
                    final updated = await widget.appState.listBookmarksForBook(
                      widget.book.id,
                    );
                    if (mounted) setState(() => _bookmarks = updated);
                  },
                ),
                onTap: () => _jumpToBookmark(bm),
              ),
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

    Widget buildTocItem(int idx) {
      final (tocIdx, entry) = indexedEntries[idx];
      final chapterBatches = _batches
          .where(
            (b) =>
                b.batchIndex >= entry.startBatchIndex &&
                b.batchIndex <= entry.endBatchIndex,
          )
          .toList();
      final totalCount = chapterBatches.length;
      final firstBatch =
          _batchByIndex(entry.startBatchIndex) ??
          (chapterBatches.isNotEmpty ? chapterBatches.first : null);
      final isPlayingHere =
          activeBatchIndex >= entry.startBatchIndex &&
          activeBatchIndex <= entry.endBatchIndex;
      final isFurthestHere =
          _furthestBatchIndex >= entry.startBatchIndex &&
          _furthestBatchIndex <= entry.endBatchIndex;
      final isAlreadyRead =
          _furthestBatchIndex > entry.endBatchIndex && !isPlayingHere;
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
                    : isFurthestHere
                    ? BorderSide(
                        color: colorScheme.primary.withAlpha(110),
                        width: 1,
                      )
                    : BorderSide.none,
              ),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                contentPadding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
                leading: Icon(
                  isPlayingHere
                      ? Icons.graphic_eq
                      : isFurthestHere
                      ? Icons.bookmark
                      : isAlreadyRead
                      ? Icons.check_circle_outline
                      : Icons.article_outlined,
                  color: isPlayingHere || isFurthestHere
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
                        'Pág. ${entry.pageNumber}'
                        '${isFurthestHere && !isPlayingHere ? ' • Tu marca' : isAlreadyRead ? ' • Leído' : ''}'
                        ' • $totalCount ${totalCount == 1 ? 'fragmento' : 'fragmentos'}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                onLongPress: firstBatch == null
                    ? null
                    : () => _showParagraphActionsSheet(
                        firstBatch,
                        isActive: isPlayingHere,
                      ),
                trailing: chapterBatches.length > 1
                    ? IconButton(
                        tooltip: isExpanded
                            ? 'Ocultar fragmentos'
                            : 'Ver fragmentos',
                        icon: Icon(
                          isExpanded ? Icons.expand_less : Icons.expand_more,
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
                      )
                    : null,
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
        ],
      );
    }

    var anchorIdx = -1;
    if (query.isEmpty && activeBatchIndex >= 0) {
      for (var i = 0; i < indexedEntries.length; i++) {
        final entry = indexedEntries[i].$2;
        if (activeBatchIndex >= entry.startBatchIndex &&
            activeBatchIndex <= entry.endBatchIndex) {
          anchorIdx = i;
        }
      }
    }

    if (anchorIdx < 0) {
      return ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 6),
        itemCount: indexedEntries.length,
        itemBuilder: (context, idx) => buildTocItem(idx),
      );
    }

    final beforeCount = anchorIdx;
    final afterCount = indexedEntries.length - anchorIdx;

    return CustomScrollView(
      key: ValueKey('toc_scroll_$_tocAnchorNonce'),
      controller: _tocScrollController,
      center: _tocCenterKey,
      slivers: [
        if (beforeCount > 0)
          SliverList.builder(
            itemCount: beforeCount,
            itemBuilder: (context, i) => buildTocItem(anchorIdx - 1 - i),
          ),
        SliverList.builder(
          key: _tocCenterKey,
          itemCount: afterCount,
          itemBuilder: (context, i) => buildTocItem(anchorIdx + i),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 80)),
      ],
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

    Widget buildBatchItem(int idx) {
      final batch = filtered[idx];
      final isActive = batch.batchIndex == activeBatchIndex;
      return ListTile(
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
      );
    }

    final anchorIdx = (query.isEmpty && activeBatchIndex >= 0)
        ? filtered.indexWhere((b) => b.batchIndex == activeBatchIndex)
        : -1;

    if (anchorIdx < 0) {
      return ListView.builder(
        itemCount: filtered.length,
        itemBuilder: (context, idx) => buildBatchItem(idx),
      );
    }

    final beforeCount = anchorIdx;
    final afterCount = filtered.length - anchorIdx;

    return CustomScrollView(
      key: ValueKey('flat_scroll_$_tocAnchorNonce'),
      controller: _flatScrollController,
      center: _flatCenterKey,
      slivers: [
        if (beforeCount > 0)
          SliverList.builder(
            itemCount: beforeCount,
            itemBuilder: (context, i) => buildBatchItem(anchorIdx - 1 - i),
          ),
        SliverList.builder(
          key: _flatCenterKey,
          itemCount: afterCount,
          itemBuilder: (context, i) => buildBatchItem(anchorIdx + i),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 80)),
      ],
    );
  }

  void _ensureWordMetricsCache() {
    if (identical(_wordCacheBatchesRef, _batches)) return;
    _wordCacheBatchesRef = _batches;
    final counts = List<int>.filled(_batches.length, 0);
    final prefixes = List<int>.filled(_batches.length, 0);
    var running = 0;
    for (var i = 0; i < _batches.length; i++) {
      prefixes[i] = running;
      final text = _batches[i].fullText.trim();
      final wc = text.isEmpty ? 1 : text.split(RegExp(r'\s+')).length;
      counts[i] = wc;
      running += wc;
    }
    _wordCounts = counts;
    _wordPrefixSums = prefixes;
    _totalBookWords = running > 0 ? running : 1;
  }

  double _computeWordLevelProgressPercent(AudioPlayer player, double posSec) {
    if (_batches.isEmpty) return 0.0;
    _ensureWordMetricsCache();
    final activeIdx = _resolveActiveBatchIndex(player, player.currentIndex);
    final furthestIdx = _furthestBatchIndex.clamp(0, _batches.length - 1);

    final int wordsRead;
    if (activeIdx >= 0 &&
        activeIdx < _batches.length &&
        activeIdx >= furthestIdx) {
      final batch = _batches[activeIdx];
      final spoken = _resolveActiveSpokenWords(batch, posSec);
      final batchWords = _wordCounts[activeIdx];
      final inBatch = spoken.words.isEmpty
          ? 0
          : (spoken.activeWordIdx + 1).clamp(1, batchWords);
      wordsRead = _wordPrefixSums[activeIdx] + inBatch;
    } else {
      wordsRead = _wordPrefixSums[furthestIdx] + _wordCounts[furthestIdx];
    }
    return ((wordsRead / _totalBookWords) * 100.0).clamp(0.0, 100.0);
  }

  Widget _buildCompactControls(BuildContext context, AudioPlayer player) {
    final colorScheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(
            color: colorScheme.outlineVariant.withAlpha(140),
            width: 1,
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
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
                  final currentMs = (_dragValueMs ?? pos.inMilliseconds.toDouble())
                      .clamp(0.0, maxMs);
                  final displayPos = Duration(milliseconds: currentMs.round());
                  return Column(
                    children: [
                      Slider(
                        value: currentMs,
                        max: maxMs,
                        onChanged: (v) => setState(() => _dragValueMs = v),
                        onChangeEnd: (v) {
                          setState(() {
                            _dragValueMs = null;
                            _autoFollow = true;
                            _lastAutoScrolledBatchIndex = null;
                          });
                          player.seek(Duration(milliseconds: v.round()));
                        },
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _formatDuration(displayPos),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          if (_batches.isNotEmpty)
                            Text(
                              '${_computeWordLevelProgressPercent(player, currentMs / 1000.0).toStringAsFixed(1)}% leído',
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          Text(
                            _formatDuration(total),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  PopupMenuButton<double>(
                    tooltip: 'Velocidad de reproducción',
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
                    child: Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text('${_speed}x'),
                    ),
                  ),
                  IconButton.filledTonal(
                    iconSize: 26,
                    onPressed: () {
                      setState(() {
                        _autoFollow = true;
                        _lastAutoScrolledBatchIndex = null;
                      });
                      widget.appState.playerService
                          .skipBy(const Duration(seconds: -10));
                    },
                    icon: const Icon(Icons.replay_10),
                    tooltip: '-10s',
                  ),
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
                  IconButton.filledTonal(
                    iconSize: 26,
                    onPressed: () {
                      setState(() {
                        _autoFollow = true;
                        _lastAutoScrolledBatchIndex = null;
                      });
                      widget.appState.playerService
                          .skipBy(const Duration(seconds: 10));
                    },
                    icon: const Icon(Icons.forward_10),
                    tooltip: '+10s',
                  ),
                  IconButton(
                    tooltip: _showSectionsView ? 'Volver al lector' : 'Índice',
                    onPressed: () => _setSectionsView(!_showSectionsView),
                    icon: Icon(
                      _showSectionsView
                          ? Icons.auto_stories_outlined
                          : Icons.toc,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _scheduleChapterIllustrationsIfNeeded(AudioBatchRecord activeBatch) {
    if (!widget.appState.illustrationsEnabled || _batches.isEmpty) return;

    final chapterIndex = activeBatch.chapterIndex;
    final activeBatchIndex = activeBatch.batchIndex;
    final needsPlan = _lastPlannedIllustrationChapter != chapterIndex;
    final needsJit = _lastJitIllustrationBatch != activeBatchIndex;
    if (!needsPlan && !needsJit) return;

    _lastPlannedIllustrationChapter = chapterIndex;
    _lastJitIllustrationBatch = activeBatchIndex;

    final chapterBatches = _batches
        .where((b) => b.chapterIndex == chapterIndex)
        .toList();

    unawaited(
      Future<void>(() async {
        if (needsPlan) {
          final planned = await widget.appState.illustrationService
              .ensureChapterPlanned(
                bookId: widget.book.id,
                chapterIndex: chapterIndex,
                chapterBatches: chapterBatches,
                style: widget.appState.illustrationStyle,
              );
          if (mounted && planned.isNotEmpty) {
            setState(() {
              final next = Map<int, BookIllustrationRecord>.of(
                _illustrationsByBatch,
              );
              for (final item in planned) {
                next.putIfAbsent(item.batchIndex, () => item);
              }
              _illustrationsByBatch = next;
            });
          }
        }
        await widget.appState.illustrationService.triggerJitForProgress(
          bookId: widget.book.id,
          chapterIndex: chapterIndex,
          activeBatchIndex: activeBatchIndex,
          furthestBatchIndex: _furthestBatchIndex,
        );
      }),
    );
  }

  List<Widget> _buildInlineBookplateIfReady(
    BuildContext context, {
    required AudioBatchRecord batch,
    required int completedBoundary,
  }) {
    final item = _illustrationsByBatch[batch.batchIndex];
    if (item == null) return const [];
    // Double-enforce zero spoilers: never reveal an illustration for a batch
    // the reader has not finished passing yet.
    if (batch.batchIndex >= completedBoundary) return const [];
    if (item.status == IllustrationStatus.hidden ||
        item.status == IllustrationStatus.planned ||
        item.status == IllustrationStatus.error) {
      return const [];
    }

    final colorScheme = Theme.of(context).colorScheme;
    if (item.status == IllustrationStatus.generating) {
      return [
        Container(
          key: ValueKey('bookplate_generating_${batch.batchIndex}'),
          margin: const EdgeInsets.fromLTRB(10, 2, 10, 14),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: colorScheme.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Ilustrando este momento…',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
            ],
          ),
        ),
      ];
    }

    final imgPath = item.localImagePath;
    if (imgPath == null || !File(imgPath).existsSync()) return const [];

    return [
      Container(
        key: ValueKey('bookplate_done_${batch.batchIndex}'),
        margin: const EdgeInsets.fromLTRB(10, 4, 10, 18),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: colorScheme.outlineVariant.withValues(alpha: 0.7),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GestureDetector(
              onTap: () => _showBookplateLightbox(context, item, imgPath),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: AspectRatio(
                  aspectRatio: 1.0,
                  child: Image.file(
                    File(imgPath),
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    item.caption,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontStyle: FontStyle.italic,
                      fontFamily: _useSerif ? 'serif' : null,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Ocultar ilustración',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  onPressed: () => unawaited(
                    widget.appState.illustrationService.hideIllustration(item),
                  ),
                  icon: const Icon(Icons.visibility_off_outlined),
                ),
              ],
            ),
          ],
        ),
      ),
    ];
  }

  void _showBookplateLightbox(
    BuildContext context,
    BookIllustrationRecord item,
    String imgPath,
  ) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            InteractiveViewer(
              minScale: 1.0,
              maxScale: 3.5,
              child: Image.file(File(imgPath), fit: BoxFit.contain),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      item.caption,
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('Cerrar'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
