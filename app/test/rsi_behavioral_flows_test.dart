import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader/app_state.dart';
import 'package:reader/core/local_tts/pocket_model_manager.dart';
import 'package:reader/core/pdf/native_pdf_page_renderer.dart';
import 'package:reader/core/pdf/pdf_word_layout.dart';
import 'package:reader/data/db/reader_database.dart';
import 'package:reader/data/models/book_models.dart';
import 'package:reader/features/player/pdf_debug_pane.dart';
import 'package:reader/features/player/player_screen.dart';
import 'package:reader/features/settings/settings_screen.dart';
import 'package:reader/features/settings/voice_profiles_sheet.dart';
import 'package:reader/main.dart';
import 'package:reader/services/audio_player_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Realistic fake `AudioPlayer` that models ExoPlayer's async MethodChannel
/// latency (~25ms) during `setAudioSources` / `insertAudioSource` so race
/// conditions between concurrent UI updates and `play()` are deterministically
/// caught in headless `flutter test`.
class _FakeAudioPlayer implements AudioPlayer {
  _FakeAudioPlayer({this.asyncDelay = const Duration(milliseconds: 25)});

  final Duration asyncDelay;

  final List<AudioSource> _sources = [];
  int? _currentIndex;
  Duration _position = Duration.zero;
  Duration _duration = const Duration(seconds: 6);
  bool _playing = false;
  int playCalls = 0;

  final _posController = StreamController<Duration>.broadcast();
  final _idxController = StreamController<int?>.broadcast();
  final _stateController = StreamController<PlayerState>.broadcast();

  void emitPosition(Duration pos) {
    _position = pos;
    if (!_posController.isClosed) _posController.add(pos);
  }

  void advanceToPlaylistIndex(int idx) {
    _currentIndex = idx;
    _position = Duration.zero;
    if (!_idxController.isClosed) _idxController.add(idx);
    if (!_posController.isClosed) _posController.add(Duration.zero);
  }

  AudioBatchRecord? get currentBatchTag {
    final idx = _currentIndex;
    if (idx == null || idx < 0 || idx >= _sources.length) return null;
    final src = _sources[idx];
    if (src is UriAudioSource) {
      final tag = src.tag;
      if (tag is AudioBatchRecord) return tag;
    }
    return null;
  }

  @override
  bool get playing => _playing;

  @override
  Duration get position => _position;

  @override
  Duration? get duration => _duration;

  @override
  int? get currentIndex => _currentIndex;

  @override
  Stream<Duration> get positionStream => _posController.stream;

  @override
  Stream<int?> get currentIndexStream => _idxController.stream;

  @override
  Stream<PlayerState> get playerStateStream => _stateController.stream;

  @override
  SequenceState get sequenceState => SequenceState(
    sequence: List<IndexedAudioSource>.from(
      _sources.whereType<IndexedAudioSource>(),
    ),
    currentIndex: _currentIndex,
    shuffleIndices: List<int>.generate(_sources.length, (i) => i),
    shuffleModeEnabled: false,
    loopMode: LoopMode.off,
  );

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> children, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    await Future<void>.delayed(asyncDelay);
    _sources
      ..clear()
      ..addAll(children);
    _currentIndex = initialIndex ?? (_sources.isEmpty ? null : 0);
    _position = initialPosition ?? Duration.zero;
    // Mirrors ExoPlayer preparing a fresh playlist: resets playing unless play()
    // is invoked AFTER setAudioSources completes.
    _playing = false;
    _duration = const Duration(seconds: 6);
    if (!_idxController.isClosed) _idxController.add(_currentIndex);
    if (!_posController.isClosed) _posController.add(_position);
    if (!_stateController.isClosed) {
      _stateController.add(PlayerState(_playing, ProcessingState.ready));
    }
    return _duration;
  }

  @override
  Future<void> addAudioSource(AudioSource audioSource) async {
    await Future<void>.delayed(asyncDelay);
    _sources.add(audioSource);
  }

  @override
  Future<void> insertAudioSource(int index, AudioSource audioSource) async {
    await Future<void>.delayed(asyncDelay);
    _sources.insert(index, audioSource);
    if (_currentIndex != null && index <= _currentIndex!) {
      _currentIndex = _currentIndex! + 1;
      if (!_idxController.isClosed) _idxController.add(_currentIndex);
    }
  }

  @override
  Future<void> clearAudioSources() async {
    _sources.clear();
    _currentIndex = null;
    _playing = false;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (index != null) {
      _currentIndex = index;
      if (!_idxController.isClosed) _idxController.add(_currentIndex);
    }
    if (position != null) {
      _position = position;
      if (!_posController.isClosed) _posController.add(_position);
    }
  }

  @override
  Future<void> play() async {
    playCalls++;
    _playing = true;
    if (!_stateController.isClosed) {
      _stateController.add(PlayerState(true, ProcessingState.ready));
    }
  }

  @override
  Future<void> pause() async {
    _playing = false;
    if (!_stateController.isClosed) {
      _stateController.add(PlayerState(false, ProcessingState.ready));
    }
  }

  @override
  Future<void> stop() async {
    _playing = false;
  }

  @override
  double get speed => 1.0;

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> dispose() async {
    await _posController.close();
    await _idxController.close();
    await _stateController.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePdfPageRenderer implements PdfPageRenderer {
  _FakePdfPageRenderer({this.pageCount = 5});

  final int pageCount;
  final List<int> renderedPageIndices = [];

  // Minimal valid 1x1 transparent PNG.
  static final Uint8List _png1x1 = Uint8List.fromList(const [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
    0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
    0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82,
  ]);

  @override
  Future<int> getPageCount(String pdfPath) async => pageCount;

  @override
  Future<Uint8List?> renderPage(
    String pdfPath, {
    required int pageIndex,
    int width = 900,
  }) async {
    renderedPageIndices.add(pageIndex);
    return _png1x1;
  }
}

class _FakePdfWordLayoutExtractor implements PdfWordLayoutExtractor {
  @override
  Future<PdfPageWordLayout?> extractPageWords(
    String pdfPath, {
    required int pageIndex,
  }) async {
    return PdfPageWordLayout(
      pageIndex: pageIndex,
      pageWidth: 612,
      pageHeight: 792,
      words: const [
        PdfWordBox(text: 'Batch', normLeft: 0.1, normTop: 0.2, normWidth: 0.1, normHeight: 0.02),
        PdfWordBox(text: 'zero', normLeft: 0.22, normTop: 0.2, normWidth: 0.08, normHeight: 0.02),
        PdfWordBox(text: 'from', normLeft: 0.32, normTop: 0.2, normWidth: 0.08, normHeight: 0.02),
        PdfWordBox(text: 'PDF', normLeft: 0.42, normTop: 0.2, normWidth: 0.07, normHeight: 0.02),
        PdfWordBox(text: 'page', normLeft: 0.51, normTop: 0.2, normWidth: 0.08, normHeight: 0.02),
        PdfWordBox(text: 'two.', normLeft: 0.61, normTop: 0.2, normWidth: 0.08, normHeight: 0.02),
      ],
    );
  }
}

class _BehavioralTestAppState extends ReaderAppState {
  _BehavioralTestAppState({
    required super.db,
    required super.playerService,
    super.pdfPageRenderer,
    super.pdfWordLayoutExtractor,
    this.onStartConversion,
  }) {
    isLoading = false;
  }

  final Future<void> Function(BookRecord book, int startFromBatchIndex)?
  onStartConversion;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> startConversion(
    BookRecord book, {
    int startFromBatchIndex = 0,
  }) async {
    if (onStartConversion != null) {
      await onStartConversion!(book, startFromBatchIndex);
    }
  }

  @override
  Future<void> refreshActiveOwnedRuntimes() async {}
}

Future<ReaderDatabase> _openInMemoryDb() async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: 3,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE books (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            pdf_local_path TEXT NOT NULL,
            language TEXT NOT NULL DEFAULT 'auto',
            tts_engine TEXT NOT NULL DEFAULT 'kokoro_local',
            voice TEXT NOT NULL DEFAULT '',
            status TEXT NOT NULL DEFAULT 'queued',
            total_batches INTEGER NOT NULL DEFAULT 0,
            completed_batches INTEGER NOT NULL DEFAULT 0,
            last_batch_index INTEGER NOT NULL DEFAULT 0,
            last_position_ms INTEGER NOT NULL DEFAULT 0,
            error_message TEXT,
            toc_json TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE audio_batches (
            book_id TEXT NOT NULL,
            batch_index INTEGER NOT NULL,
            chapter_index INTEGER NOT NULL,
            chapter_title TEXT NOT NULL,
            local_audio_path TEXT,
            duration_sec REAL NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'pending',
            preview_text TEXT NOT NULL DEFAULT '',
            chunk_timings_json TEXT NOT NULL DEFAULT '',
            PRIMARY KEY (book_id, batch_index)
          )
        ''');
        await db.execute('''
          CREATE TABLE owned_runtimes (
            runtime_name TEXT PRIMARY KEY,
            accelerator TEXT,
            created_at TEXT NOT NULL
          )
        ''');
      },
    ),
  );
  return ReaderDatabase(database: db);
}

void main() {
  group('RSI Behavioral E2E — Real SQLite + AudioPlayerService + PlayerScreen', () {
    testWidgets(
      'Flow 1: tapping a pending section auto-plays immediately when synthesized (no race condition)',
      (tester) async {
        late _FakeAudioPlayer fakePlayer;
        late _BehavioralTestAppState appState;

        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          fakePlayer = _FakeAudioPlayer(
            asyncDelay: const Duration(milliseconds: 25),
          );
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 21);

          final book = BookRecord(
            id: 'book-autoplay',
            title: 'Three Body',
            pdfLocalPath: '/tmp/tb.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.queued,
            totalBatches: 3,
            completedBatches: 0,
            tocEntries: const [
              TocEntry(
                title: 'Chapter 1',
                level: 0,
                pageNumber: 1,
                startBatchIndex: 0,
                endBatchIndex: 0,
                source: 'headings',
              ),
              TocEntry(
                title: 'Chapter 2: Red Coast',
                level: 0,
                pageNumber: 10,
                startBatchIndex: 1,
                endBatchIndex: 2,
                source: 'headings',
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            const AudioBatchRecord(
              bookId: 'book-autoplay',
              batchIndex: 0,
              chapterIndex: 0,
              chapterTitle: 'Chapter 1',
              previewText: 'Opening sentence of chapter one.',
              status: 'pending',
            ),
            const AudioBatchRecord(
              bookId: 'book-autoplay',
              batchIndex: 1,
              chapterIndex: 1,
              chapterTitle: 'Chapter 2: Red Coast',
              previewText: 'Ye Wenjie looked up at the antenna.',
              status: 'pending',
            ),
            const AudioBatchRecord(
              bookId: 'book-autoplay',
              batchIndex: 2,
              chapterIndex: 1,
              chapterTitle: 'Chapter 2: Red Coast',
              previewText: 'The signal traveled across the void.',
              status: 'pending',
            ),
          ]);

          appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
            onStartConversion: (b, startIdx) async {
              // Simulate batch completion + the REAL double notifyListeners()
              // that ReaderAppState fires (progressStream + refreshBooks).
              await db.markBatchCompleted(
                bookId: b.id,
                batchIndex: startIdx,
                localAudioPath: '/tmp/batch_$startIdx.wav',
                durationSec: 5.0,
                chunkTimings: const [
                  ChunkTiming(
                    startSec: 0.0,
                    endSec: 5.0,
                    text: 'Ye Wenjie looked up at the antenna.',
                  ),
                ],
              );
              appState.notifyListeners();
              await Future<void>.delayed(const Duration(milliseconds: 5));
              appState.notifyListeners();
            },
          );

          await tester.pumpWidget(
            MaterialApp(
              home: PlayerScreen(appState: appState, book: book),
            ),
          );
          for (var i = 0;
              i < 40 && find.text('Chapter 2: Red Coast').evaluate().isEmpty;
              i++) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
            await tester.pump();
          }

          // Tap pending "Chapter 2: Red Coast" in the interactive TOC.
          expect(find.text('Chapter 2: Red Coast'), findsOneWidget);
          await tester.tap(find.text('Chapter 2: Red Coast'));
          await tester.pump();

          // Wait for async setAudioSources + double notifyListeners to settle
          // (bounded poll avoids flakiness under parallel test CPU load).
          for (var i = 0; i < 40 && !fakePlayer.playing; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
            await tester.pump();
          }

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });

        expect(
          fakePlayer.playing,
          isTrue,
          reason:
              'Player must auto-start playback without requiring a second tap.',
        );
        expect(fakePlayer.currentBatchTag?.batchIndex, 1);
      },
    );

    test(
      'Flow 2: autosave checkpoint survives background conversion and cold reopen (real SQLite)',
      () async {
        final db = await _openInMemoryDb();
        final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
        final playerService = AudioPlayerService(db: db, player: fakePlayer);
        final now = DateTime.utc(2026, 12, 21);

        final book = BookRecord(
          id: 'book-autosave',
          title: 'Autosave Book',
          pdfLocalPath: '/tmp/as.pdf',
          language: 'en',
          ttsEngine: TtsEngineOption.kokoroLocal.id,
          voice: 'af_heart',
          status: BookStatus.converting,
          totalBatches: 10,
          completedBatches: 8,
          lastBatchIndex: 0,
          lastPositionMs: 0,
          tocEntries: const [
            TocEntry(
              title: 'Chapter 1',
              level: 0,
              pageNumber: 1,
              startBatchIndex: 0,
              endBatchIndex: 9,
              source: 'headings',
            ),
          ],
          createdAt: now,
          updatedAt: now,
        );
        await db.upsertBook(book);
        await db.upsertBatches([
          for (var i = 0; i < 10; i++)
            AudioBatchRecord(
              bookId: 'book-autosave',
              batchIndex: i,
              chapterIndex: 0,
              chapterTitle: 'Chapter 1',
              localAudioPath: i < 8 ? '/tmp/b_$i.wav' : null,
              durationSec: i < 8 ? 6.0 : 0.0,
              status: i < 8 ? 'done' : 'pending',
              previewText: 'Paragraph $i text.',
            ),
        ]);

        // Load book and advance playback to batch 5 @ 2350ms.
        await playerService.loadBook(book, await db.listBatchesForBook(book.id));
        await playerService.seekToBatch(5);
        fakePlayer.emitPosition(const Duration(milliseconds: 2350));
        await playerService.saveCheckpointNow();

        // Simulate background ConversionService updating book progress using
        // its stale initial BookRecord (which had lastBatchIndex: 0).
        await db.updateBookMetadataPreservingCheckpoint(
          book.copyWith(completedBatches: 9, status: BookStatus.converting),
        );

        final persisted = await db.getBook(book.id);
        expect(persisted, isNotNull);
        expect(persisted!.lastBatchIndex, 5);
        expect(persisted.lastPositionMs, 2350);
        expect(persisted.completedBatches, 9);

        // Simulate cold restart: fresh AudioPlayerService loads persisted book.
        final freshFakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
        final freshService = AudioPlayerService(db: db, player: freshFakePlayer);
        await freshService.loadBook(
          persisted,
          await db.listBatchesForBook(book.id),
        );
        expect(freshFakePlayer.currentBatchTag?.batchIndex, 5);
        expect(freshFakePlayer.position.inMilliseconds, 2350);

        await playerService.dispose();
        await freshService.dispose();
      },
    );

    testWidgets(
      'Flow 3: infinite-scroll auto-follows active batch and yields only to human drag',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 21);

          final book = BookRecord(
            id: 'book-scroll',
            title: 'Infinite Scroll Book',
            pdfLocalPath: '/tmp/sc.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 25,
            completedBatches: 25,
            tocEntries: const [
              TocEntry(
                title: 'Chapter 1',
                level: 0,
                pageNumber: 1,
                startBatchIndex: 0,
                endBatchIndex: 24,
                source: 'headings',
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            for (var i = 0; i < 25; i++)
              AudioBatchRecord(
                bookId: 'book-scroll',
                batchIndex: i,
                chapterIndex: 0,
                chapterTitle: 'Chapter 1',
                localAudioPath: '/tmp/sc_$i.wav',
                durationSec: 5.0,
                status: 'done',
                previewText:
                    'Paragraph number $i with enough text to occupy multiple lines in the large karaoke reader viewport.',
                chunkTimings: [
                  ChunkTiming(
                    startSec: 0,
                    endSec: 5,
                    text:
                        'Paragraph number $i with enough text to occupy multiple lines in the large karaoke reader viewport.',
                  ),
                ],
              ),
          ]);

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: PlayerScreen(appState: appState, book: book),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();

          final scrollView = tester.widget<CustomScrollView>(
            find.byType(CustomScrollView),
          );
          final controller = scrollView.controller!;
          expect(controller.offset, 0.0);

          // Advance playback several paragraphs forward — viewport must auto-scroll!
          fakePlayer.advanceToPlaylistIndex(1);
          await tester.pumpAndSettle();
          fakePlayer.advanceToPlaylistIndex(4);
          await tester.pumpAndSettle();
          fakePlayer.advanceToPlaylistIndex(7);
          await tester.pumpAndSettle();

          expect(
            controller.offset,
            greaterThan(50.0),
            reason:
                'Infinite-scroll reader must automatically scroll down as active batch advances.',
          );
          expect(find.text('Volver al audio'), findsNothing);

          // Now perform a genuine human finger drag — auto-follow should pause
          // and surface the "Volver al audio" button.
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, 260),
          );
          await tester.pumpAndSettle();
          expect(find.text('Volver al audio'), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 4: landscape reader uses full-height side-rail layout with zero overflow',
      (tester) async {
        tester.view.physicalSize = const Size(915, 412);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 22);

          final book = BookRecord(
            id: 'book-landscape',
            title: 'Landscape Book',
            pdfLocalPath: '/tmp/ls.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 4,
            completedBatches: 4,
            tocEntries: const [
              TocEntry(
                title: 'Chapter 1',
                level: 0,
                pageNumber: 1,
                startBatchIndex: 0,
                endBatchIndex: 3,
                source: 'headings',
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            for (var i = 0; i < 4; i++)
              AudioBatchRecord(
                bookId: 'book-landscape',
                batchIndex: i,
                chapterIndex: 0,
                chapterTitle: 'Chapter 1',
                localAudioPath: '/tmp/ls_$i.wav',
                durationSec: 5.0,
                status: 'done',
                previewText: 'Landscape reading paragraph $i.',
              ),
          ]);

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: PlayerScreen(appState: appState, book: book),
            ),
          );
          for (var i = 0; i < 40 && find.byType(CustomScrollView).evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
          await tester.pumpAndSettle();

          // In landscape reader mode, AppBar is hidden so the full vertical height
          // goes to the karaoke text + slim side rail.
          expect(find.byType(AppBar), findsNothing);
          expect(find.byType(CustomScrollView), findsOneWidget);
          expect(find.byIcon(Icons.text_fields), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 5: Contenido and Fragmentos anchor directly on current playback progress and re-anchor Lector on return',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 22);

          final tocEntries = [
            for (var i = 0; i < 25; i++)
              TocEntry(
                title: 'Chapter ${i + 1}',
                level: 0,
                pageNumber: i + 1,
                startBatchIndex: i,
                endBatchIndex: i,
                source: 'headings',
              ),
          ];

          final book = BookRecord(
            id: 'book-toc-anchor',
            title: 'Long Novel',
            pdfLocalPath: '/tmp/long.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 25,
            completedBatches: 25,
            lastBatchIndex: 18,
            lastPositionMs: 1200,
            tocEntries: tocEntries,
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            for (var i = 0; i < 25; i++)
              AudioBatchRecord(
                bookId: 'book-toc-anchor',
                batchIndex: i,
                chapterIndex: i,
                chapterTitle: 'Chapter ${i + 1}',
                localAudioPath: '/tmp/long_$i.wav',
                durationSec: 5.0,
                status: 'done',
                previewText: 'Paragraph text for chapter ${i + 1}.',
              ),
          ]);

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: PlayerScreen(appState: appState, book: book),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();

          // Switch to Índice (Contenido) — Chapter 19 (batchIndex 18) must be
          // anchored immediately in view rather than starting at Chapter 1.
          await tester.tap(find.text('Índice'));
          await tester.pumpAndSettle();

          expect(find.text('Chapter 19'), findsOneWidget);
          expect(find.text('Chapter 1'), findsNothing);

          // Switch to Fragmentos — fragment 19 must also be anchored in view.
          await tester.tap(find.text('Fragmentos'));
          await tester.pumpAndSettle();

          expect(find.text('19. Chapter 19'), findsOneWidget);

          // Return to Lector — should re-anchor cleanly on batch 18.
          await tester.tap(find.text('Lector'));
          await tester.pumpAndSettle();

          expect(find.text('Paragraph text for chapter 19.'), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 6: karaoke auto-scroll works forward, backward into reverse sliver, and on in-reader paragraph tap',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 22);

          final book = BookRecord(
            id: 'book-bidir-scroll',
            title: 'Bidirectional Scroll Book',
            pdfLocalPath: '/tmp/bidir.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 30,
            completedBatches: 30,
            lastBatchIndex: 15,
            lastPositionMs: 0,
            tocEntries: const [
              TocEntry(
                title: 'Chapter 1',
                level: 0,
                pageNumber: 1,
                startBatchIndex: 0,
                endBatchIndex: 29,
                source: 'headings',
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            for (var i = 0; i < 30; i++)
              AudioBatchRecord(
                bookId: 'book-bidir-scroll',
                batchIndex: i,
                chapterIndex: 0,
                chapterTitle: 'Chapter 1',
                localAudioPath: '/tmp/bidir_$i.wav',
                durationSec: 5.0,
                status: 'done',
                previewText:
                    'Bidirectional paragraph $i with enough text to occupy multiple lines in the reader viewport.',
                chunkTimings: [
                  ChunkTiming(
                    startSec: 0,
                    endSec: 5,
                    text:
                        'Bidirectional paragraph $i with enough text to occupy multiple lines in the reader viewport.',
                  ),
                ],
              ),
          ]);

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: PlayerScreen(appState: appState, book: book),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();

          final scrollView = tester.widget<CustomScrollView>(
            find.byType(CustomScrollView),
          );
          final controller = scrollView.controller!;

          // 1. Advance forward (15 -> 18): offset must increase.
          fakePlayer.advanceToPlaylistIndex(18);
          await tester.pumpAndSettle();
          final forwardOffset = controller.offset;
          expect(forwardOffset, greaterThan(100.0));

          // 2. Step backward into the reverse sliver (18 -> 12): either
          // smoothly scrolls backward or cleanly recenters on batch 12.
          fakePlayer.advanceToPlaylistIndex(12);
          await tester.pumpAndSettle();
          expect(controller.offset, lessThan(forwardOffset));
          expect(
            find.textContaining(
              'Bidirectional paragraph 12',
              findRichText: true,
            ),
            findsOneWidget,
          );

          // 3. Tap a visible paragraph below (13) directly in the reader:
          // viewport must scroll down to center paragraph 13.
          final beforeTapOffset = controller.offset;
          await tester.tap(find.textContaining('Bidirectional paragraph 13'));
          await tester.pumpAndSettle();
          expect(controller.offset, greaterThan(beforeTapOffset + 50.0));
          expect(find.text('Volver al audio'), findsNothing);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 7: theme, font size, and serif preferences persist in SQLite and apply app-wide',
      (tester) async {
        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );

          appState.setAppTheme(AppThemeOption.sepia);
          appState.setReaderFontSize(24.0);
          appState.setReaderUseSerif(false);
          await Future<void>.delayed(const Duration(milliseconds: 30));

          // Verify SQLite persistence across cold reload.
          final prefs = await db.getAllPrefs();
          expect(prefs['app_theme'], 'sepia');
          expect(prefs['reader_font_size'], '24.0');
          expect(prefs['reader_use_serif'], 'false');

          // Verify ReaderApp applies full Sepia palette app-wide (warm brown, not blue).
          await tester.pumpWidget(ReaderApp(appState: appState));
          await tester.pumpAndSettle();

          final matApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
          expect(matApp.themeMode, ThemeMode.light);
          expect(matApp.theme?.scaffoldBackgroundColor, const Color(0xFFF4ECD8));
          expect(matApp.theme?.colorScheme.primary, const Color(0xFF7A4B22));

          // Switch to AMOLED and confirm pure black scaffold.
          appState.setAppTheme(AppThemeOption.amoled);
          await tester.pumpAndSettle();
          final amoledApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
          expect(amoledApp.themeMode, ThemeMode.dark);
          expect(
            amoledApp.darkTheme?.scaffoldBackgroundColor,
            const Color(0xFF000000),
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 8: dual-position reading progress preserves furthest bookmark on back-navigation and allows manual override',
      (tester) async {
        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 23);

          final book = BookRecord(
            id: 'book-dual-progress',
            title: 'Dune',
            pdfLocalPath: '/tmp/dune.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 20,
            completedBatches: 20,
            lastBatchIndex: 0,
            furthestBatchIndex: 0,
            tocEntries: const [
              TocEntry(
                title: 'Chapter 1',
                level: 0,
                pageNumber: 1,
                startBatchIndex: 0,
                endBatchIndex: 19,
                source: 'headings',
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            for (var i = 0; i < 20; i++)
              AudioBatchRecord(
                bookId: 'book-dual-progress',
                batchIndex: i,
                chapterIndex: 0,
                chapterTitle: 'Chapter 1',
                localAudioPath: '/tmp/dune_$i.wav',
                durationSec: 5.0,
                status: 'done',
                previewText: 'Dune paragraph $i.',
              ),
          ]);

          // 1. Reading forward to batch 14 advances both current and furthest.
          await db.updatePlaybackPosition(
            book.id,
            batchIndex: 14,
            positionMs: 2500,
          );
          var reloaded = (await db.getBook(book.id))!;
          expect(reloaded.lastBatchIndex, 14);
          expect(reloaded.furthestBatchIndex, 14);
          expect((reloaded.readingProgress * 100).round(), 75);

          // 2. Jumping back to batch 2 to re-read preserves furthest == 14!
          await db.updatePlaybackPosition(
            book.id,
            batchIndex: 2,
            positionMs: 500,
          );
          reloaded = (await db.getBook(book.id))!;
          expect(reloaded.lastBatchIndex, 2);
          expect(reloaded.furthestBatchIndex, 14);

          // 3. PlayerScreen shows "Volver a tu marca (75%)" pill when browsing earlier.
          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );
          await tester.pumpWidget(
            MaterialApp(
              home: PlayerScreen(appState: appState, book: reloaded),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();

          expect(find.text('Volver a tu marca (75%)'), findsOneWidget);

          // 4. Manual override ("Fijar mi progreso aquí") moves furthest backward to batch 2.
          await appState.setFurthestBookmark(book.id, batchIndex: 2);
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pumpAndSettle();

          reloaded = (await db.getBook(book.id))!;
          expect(reloaded.furthestBatchIndex, 2);
          expect((reloaded.readingProgress * 100).round(), 15);
          expect(find.text('Volver a tu marca (75%)'), findsNothing);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 9: unified bookmarks (auto_furthest + manual), Marcadores tab, and non-fullscreen chapter progress bar',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 23);

          final toc = const [
            TocEntry(
              title: 'Chapter 1: Arrakis',
              level: 0,
              pageNumber: 1,
              startBatchIndex: 0,
              endBatchIndex: 4,
              source: 'headings',
            ),
            TocEntry(
              title: 'Chapter 2: The Gom Jabbar',
              level: 0,
              pageNumber: 15,
              startBatchIndex: 5,
              endBatchIndex: 9,
              source: 'headings',
            ),
          ];

          final book = BookRecord(
            id: 'book-unified-bm',
            title: 'Dune Unified',
            pdfLocalPath: '/tmp/dune_u.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 10,
            completedBatches: 10,
            lastBatchIndex: 7,
            furthestBatchIndex: 7,
            lastReadAt: now,
            tocEntries: toc,
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            for (var i = 0; i < 10; i++)
              AudioBatchRecord(
                bookId: 'book-unified-bm',
                batchIndex: i,
                chapterIndex: i < 5 ? 0 : 1,
                chapterTitle: i < 5
                    ? 'Chapter 1: Arrakis'
                    : 'Chapter 2: The Gom Jabbar',
                localAudioPath: '/tmp/du_$i.wav',
                durationSec: 5.0,
                status: 'done',
                previewText: 'Unified bookmark text $i.',
              ),
          ]);

          // Verify BookReadingMetrics computes both book % (80%) and chapter % (60%).
          final metrics = BookReadingMetrics.compute(book: book);
          expect(metrics.bookProgressPercent, 80);
          expect(metrics.currentChapter?.title, 'Chapter 2: The Gom Jabbar');
          expect(metrics.chapterProgressPercent, 60);

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: PlayerScreen(appState: appState, book: book),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));
          await tester.pumpAndSettle();

          // Outside fullscreen, the chapter progress bar shows "60% del cap."
          expect(find.text('60% del cap.'), findsOneWidget);

          // Toggle 1-tap manual bookmark in AppBar.
          await tester.tap(find.byIcon(Icons.bookmark_border));
          for (var i = 0; i < 40 && find.byIcon(Icons.bookmark).evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
          await tester.pumpAndSettle();
          expect(find.byIcon(Icons.bookmark), findsOneWidget);

          // Enter fullscreen -> chapter progress bar hides cleanly.
          await tester.tap(find.byIcon(Icons.fullscreen));
          await tester.pump(const Duration(seconds: 3));
          await tester.pumpAndSettle();
          expect(find.text('60% del cap.'), findsNothing);

          // Exit fullscreen, open Índice -> Marcadores tab shows both auto & manual bookmarks.
          await tester.tap(find.byIcon(Icons.fullscreen_exit));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Índice'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Marcadores'));
          await tester.pumpAndSettle();

          expect(find.text('Progreso automático'), findsOneWidget);
          expect(find.text('Marcadores guardados (1)'), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 10: side-by-side PDF debug split view toggles in 1 tap and auto-syncs page image with active batch',
      (tester) async {
        tester.view.physicalSize = const Size(915, 412);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final fakeRenderer = _FakePdfPageRenderer(pageCount: 5);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 24);

          final book = BookRecord(
            id: 'book-debug-pdf',
            title: 'PDF Audit Book',
            pdfLocalPath: '/tmp/audit.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 3,
            completedBatches: 3,
            lastBatchIndex: 0,
            tocEntries: const [
              TocEntry(
                title: 'Chapter 1',
                level: 0,
                pageNumber: 2,
                startBatchIndex: 0,
                endBatchIndex: 2,
                source: 'headings',
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches(const [
            AudioBatchRecord(
              bookId: 'book-debug-pdf',
              batchIndex: 0,
              chapterIndex: 0,
              chapterTitle: 'Chapter 1',
              localAudioPath: '/tmp/a0.wav',
              durationSec: 5.0,
              status: 'done',
              previewText: 'Batch zero from PDF page two.',
              pageNumber: 2,
            ),
            AudioBatchRecord(
              bookId: 'book-debug-pdf',
              batchIndex: 1,
              chapterIndex: 0,
              chapterTitle: 'Chapter 1',
              localAudioPath: '/tmp/a1.wav',
              durationSec: 5.0,
              status: 'done',
              previewText: 'Batch one from PDF page four.',
              pageNumber: 4,
            ),
            AudioBatchRecord(
              bookId: 'book-debug-pdf',
              batchIndex: 2,
              chapterIndex: 0,
              chapterTitle: 'Chapter 1',
              localAudioPath: '/tmp/a2.wav',
              durationSec: 5.0,
              status: 'done',
              previewText: 'Batch two from PDF page five.',
              pageNumber: 5,
            ),
          ]);

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
            pdfPageRenderer: fakeRenderer,
            pdfWordLayoutExtractor: _FakePdfWordLayoutExtractor(),
          );

          await tester.pumpWidget(
            MaterialApp(
              home: PlayerScreen(appState: appState, book: book),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));
          await tester.pumpAndSettle();

          // Tap the 1-tap Debug PDF Compare toggle -> opens split view on PDF Page 2.
          await tester.tap(find.byIcon(Icons.compare_outlined));
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();

          expect(find.textContaining('PDF Pág. 2/5'), findsOneWidget);
          expect(find.byKey(const ValueKey('pdf_karaoke_overlay')), findsOneWidget);
          expect(fakeRenderer.renderedPageIndices, contains(1)); // 0-based page 2

          // Expand to 100% Full-Screen PDF Karaoke mode (hides left text list).
          await tester.tap(find.byIcon(Icons.open_in_full));
          await tester.pumpAndSettle();
          expect(find.byType(CustomScrollView), findsNothing);
          expect(find.byKey(const ValueKey('pdf_karaoke_overlay')), findsOneWidget);

          // Collapse back to 50/50 split view.
          await tester.tap(find.byIcon(Icons.close_fullscreen));
          await tester.pumpAndSettle();
          expect(find.byType(CustomScrollView), findsOneWidget);

          // Advance playback to batch 1 (pageNumber 4) -> right pane auto-syncs to PDF Page 4!
          fakePlayer.advanceToPlaylistIndex(1);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();

          expect(find.textContaining('PDF Pág. 4/5'), findsOneWidget);
          expect(fakeRenderer.renderedPageIndices, contains(3)); // 0-based page 4

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 11: manual scroll persists a second automatic bookmark (auto_scroll) and surfaces it in Marcadores',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 24);

          final book = BookRecord(
            id: 'book-auto-scroll-bm',
            title: 'Manual Scroll Bookmark Book',
            pdfLocalPath: '/tmp/scroll_bm.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 20,
            completedBatches: 20,
            lastBatchIndex: 0,
            furthestBatchIndex: 0,
            tocEntries: const [
              TocEntry(
                title: 'Chapter 1',
                level: 0,
                pageNumber: 1,
                startBatchIndex: 0,
                endBatchIndex: 19,
                source: 'headings',
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            for (var i = 0; i < 20; i++)
              AudioBatchRecord(
                bookId: 'book-auto-scroll-bm',
                batchIndex: i,
                chapterIndex: 0,
                chapterTitle: 'Chapter 1',
                localAudioPath: '/tmp/sb_$i.wav',
                durationSec: 5.0,
                status: 'done',
                previewText:
                    'Scroll bookmark paragraph $i with enough text to occupy multiple lines in the reader viewport.',
              ),
          ]);

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: PlayerScreen(appState: appState, book: book),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));
          await tester.pumpAndSettle();

          // Perform a genuine manual drag downward into the book.
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, -420),
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));
          await tester.pumpAndSettle();

          // Verify SQLite persisted the single auto_scroll bookmark at batch > 0.
          final bookmarks = await db.listBookmarksForBook(book.id);
          final scrollBms =
              bookmarks.where((b) => b.kind == BookmarkKind.autoScroll).toList();
          expect(scrollBms.length, 1);
          expect(scrollBms.first.batchIndex, greaterThan(0));

          // Open Índice -> Marcadores and confirm "Último scroll manual" is visible.
          await tester.tap(find.text('Índice'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Marcadores'));
          await tester.pumpAndSettle();

          expect(find.textContaining('Último scroll manual'), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 12: voice cloning SQLite DB v8 persistence (ES + EN) and Settings Mi Voz card render',
      (tester) async {
        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final now = DateTime.utc(2026, 12, 24);

          final profile = VoiceProfileRecord(
            id: 'voice-1',
            name: 'Mi Voz Natural',
            defaultLanguage: 'es',
            createdAt: now,
          );
          await db.upsertVoiceProfile(profile);
          await db.upsertVoiceSample(
            VoiceSampleRecord(
              id: 'voice-1_es',
              profileId: 'voice-1',
              language: 'es',
              wavPath: '/tmp/voice_es.wav',
              durationSec: 9.4,
              createdAt: now,
            ),
          );
          await db.upsertVoiceSample(
            VoiceSampleRecord(
              id: 'voice-1_en',
              profileId: 'voice-1',
              language: 'en',
              wavPath: '/tmp/voice_en.wav',
              durationSec: 8.8,
              createdAt: now,
            ),
          );

          final loaded = await db.listVoiceProfiles();
          // Legacy bilingual profile auto-splits into 2 clean 1-language profiles (ES + EN)!
          expect(loaded.length, 2);
          final esProf = loaded.firstWhere((p) => p.effectiveLanguage == 'es');
          final enProf = loaded.firstWhere((p) => p.effectiveLanguage == 'en');
          expect(esProf.name, 'Mi Voz Natural');
          expect(esProf.primarySample?.durationSec, 9.4);
          expect(enProf.name, 'Mi Voz Natural (EN)');
          expect(enProf.primarySample?.durationSec, 8.8);

          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final appState = _BehavioralTestAppState(
            db: db,
            playerService: AudioPlayerService(db: db, player: fakePlayer),
          );
          appState.voiceProfiles = loaded;

          await tester.pumpWidget(
            MaterialApp(home: SettingsScreen(appState: appState)),
          );
          await tester.pumpAndSettle();

          expect(find.text('Mi Voz (Clonación Offline)'), findsOneWidget);
          expect(find.textContaining('Mi Voz Natural'), findsOneWidget);
          expect(find.text('Gestionar mis voces'), findsOneWidget);

          for (final p in loaded) {
            await db.deleteVoiceProfile(p.id);
          }
          expect(await db.listVoiceProfiles(), isEmpty);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 13: PdfDebugPane tap-to-jump extracts tapped word context and auto-advances pages',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fakeRenderer = _FakePdfPageRenderer();
        final fakeExtractor = _FakePdfWordLayoutExtractor();
        int? tappedPage;
        List<String> tappedWords = const [];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PdfDebugPane(
                pdfPath: '/tmp/sample.pdf',
                syncedPageNumber: 1,
                activeBatchIndex: 0,
                renderer: fakeRenderer,
                wordLayoutExtractor: fakeExtractor,
                onTapPdfPage: (page, words) {
                  tappedPage = page;
                  tappedWords = words;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('PDF Pág. 1/5'), findsOneWidget);

        final tapSurface = find.byKey(const ValueKey('pdf_tap_surface'));
        expect(tapSurface, findsOneWidget);
        await tester.tap(tapSurface);
        await tester.pumpAndSettle();

        expect(tappedPage, 1);
        expect(tappedWords, isNotEmpty);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PdfDebugPane(
                pdfPath: '/tmp/sample.pdf',
                syncedPageNumber: 2,
                activeBatchIndex: 5,
                renderer: fakeRenderer,
                wordLayoutExtractor: fakeExtractor,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('PDF Pág. 2/5'), findsOneWidget);

        // Rotate to landscape (915x412): PdfDebugPane automatically switches to
        // readable Fit-Width scrollable mode with compact single-row header.
        tester.view.physicalSize = const Size(915, 412);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('pdf_fit_width_scroll')), findsOneWidget);
        expect(find.textContaining('PDF Pág. 2/5 · Lote 6'), findsOneWidget);
      },
    );

    testWidgets(
      'Flow 14: detects legacy slicing_version in SQLite DB v9 and surfaces single-chapter upgrade banner',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 24);

          final book = BookRecord(
            id: 'book-legacy-slicing',
            title: 'Legacy Slicing Book',
            pdfLocalPath: '/tmp/legacy_slice.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 2,
            completedBatches: 2,
            lastBatchIndex: 0,
            tocEntries: const [
              TocEntry(
                title: 'Chapter 1',
                level: 0,
                pageNumber: 1,
                startBatchIndex: 0,
                endBatchIndex: 1,
                source: 'headings',
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            const AudioBatchRecord(
              bookId: 'book-legacy-slicing',
              batchIndex: 0,
              chapterIndex: 0,
              chapterTitle: 'Chapter 1',
              localAudioPath: '/tmp/ls_0.wav',
              durationSec: 4.0,
              status: 'done',
              previewText: 'Legacy sliced sentence one.',
              slicingVersion: 'v1-legacy',
            ),
            const AudioBatchRecord(
              bookId: 'book-legacy-slicing',
              batchIndex: 1,
              chapterIndex: 0,
              chapterTitle: 'Chapter 1',
              localAudioPath: '/tmp/ls_1.wav',
              durationSec: 4.0,
              status: 'done',
              previewText: 'Legacy sliced sentence two.',
              slicingVersion: 'v1-legacy',
            ),
          ]);

          final persisted = await db.listBatchesForBook(book.id);
          expect(persisted.first.slicingVersion, 'v1-legacy');

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );
          await tester.pumpWidget(
            MaterialApp(
              home: PlayerScreen(appState: appState, book: book),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey('legacy_slicing_banner')),
            findsOneWidget,
          );
          expect(find.text('Este cap.'), findsOneWidget);
          expect(find.text('Todo el libro'), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 15: tapping an ungenerated batch immediately pauses stale playback and waits cleanly without playing random audio',
      (tester) async {
        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 24);

          final book = BookRecord(
            id: 'book-pending-pause',
            title: 'Pending Pause Test',
            pdfLocalPath: '/tmp/pp.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.paused,
            totalBatches: 3,
            completedBatches: 1,
            lastBatchIndex: 0,
            tocEntries: const [
              TocEntry(
                title: 'Chapter 1',
                level: 0,
                pageNumber: 1,
                startBatchIndex: 0,
                endBatchIndex: 2,
                source: 'headings',
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            const AudioBatchRecord(
              bookId: 'book-pending-pause',
              batchIndex: 0,
              chapterIndex: 0,
              chapterTitle: 'Chapter 1',
              localAudioPath: '/tmp/pp_0.wav',
              durationSec: 5.0,
              status: 'done',
              previewText: 'First already synthesized paragraph.',
            ),
            const AudioBatchRecord(
              bookId: 'book-pending-pause',
              batchIndex: 1,
              chapterIndex: 0,
              chapterTitle: 'Chapter 1',
              status: 'pending',
              previewText: 'Second ungenerated paragraph waiting for audio.',
            ),
            const AudioBatchRecord(
              bookId: 'book-pending-pause',
              batchIndex: 2,
              chapterIndex: 0,
              chapterTitle: 'Chapter 1',
              status: 'pending',
              previewText: 'Third ungenerated paragraph.',
            ),
          ]);

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );

          await tester.pumpWidget(
            MaterialApp(home: PlayerScreen(appState: appState, book: book)),
          );
          for (var i = 0; i < 40 && find.byType(CustomScrollView).evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
          await tester.pumpAndSettle();

          // Start playing batch 0.
          await fakePlayer.play();
          expect(fakePlayer.playing, isTrue);

          // Tap the ungenerated batch 1 -> playback MUST pause immediately!
          await tester.tap(find.text('Second ungenerated paragraph waiting for audio.'));
          await Future<void>.delayed(const Duration(milliseconds: 30));
          await tester.pump();
          expect(fakePlayer.playing, isFalse);

          // Now finish synthesizing batch 1 -> auto-plays batch 1 (and NOT batch 0).
          await db.markBatchCompleted(
            bookId: book.id,
            batchIndex: 1,
            localAudioPath: '/tmp/pp_1.wav',
            durationSec: 4.0,
            chunkTimings: const [
              ChunkTiming(
                startSec: 0,
                endSec: 4,
                text: 'Second ungenerated paragraph waiting for audio.',
              ),
            ],
          );
          appState.notifyListeners();
          for (var i = 0; i < 40 && !fakePlayer.playing; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
          expect(fakePlayer.playing, isTrue);
          expect(fakePlayer.currentIndex, 1);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 16: Volver a tu marca and Volver al audio never overlap and never jump backwards on stale auto_furthest bookmark',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 25);

          final book = BookRecord(
            id: 'book-pills-sync',
            title: 'Pills Sync Book',
            pdfLocalPath: '/tmp/pills.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 20,
            completedBatches: 20,
            lastBatchIndex: 5,
            furthestBatchIndex: 15,
            tocEntries: const [
              TocEntry(
                title: 'Chapter 1',
                level: 0,
                pageNumber: 1,
                startBatchIndex: 0,
                endBatchIndex: 19,
                source: 'headings',
              ),
            ],
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            for (var i = 0; i < 20; i++)
              AudioBatchRecord(
                bookId: book.id,
                batchIndex: i,
                chapterIndex: 0,
                chapterTitle: 'Chapter 1',
                localAudioPath: '/tmp/ps_$i.wav',
                durationSec: 4.0,
                status: 'done',
                previewText: 'Paragraph $i with enough text to scroll freely in the reader.',
              ),
          ]);
          // Intentionally insert a STALE auto_furthest bookmark pointing backwards (batch 1 < active 5).
          await db.upsertBookmark(
            BookmarkRecord(
              id: BookmarkRecord.autoFurthestId(book.id),
              bookId: book.id,
              kind: BookmarkKind.autoFurthest,
              batchIndex: 1,
              createdAt: now,
              updatedAt: now,
            ),
          );

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );

          await tester.pumpWidget(
            MaterialApp(home: PlayerScreen(appState: appState, book: book)),
          );
          for (var i = 0; i < 40 && find.byType(CustomScrollView).evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
          await tester.pumpAndSettle();

          // Drag manually so BOTH "Volver a tu marca" and "Volver al audio" appear simultaneously.
          await tester.drag(find.byType(CustomScrollView), const Offset(0, -240));
          await tester.pumpAndSettle();

          final markBtn = find.byKey(const ValueKey('btn_return_to_mark'));
          final audioBtn = find.byKey(const ValueKey('btn_return_to_audio'));
          expect(markBtn, findsOneWidget);
          expect(audioBtn, findsOneWidget);

          // Invariant 1: the two pills MUST NOT overlap on screen!
          final markRect = tester.getRect(markBtn);
          final audioRect = tester.getRect(audioBtn);
          expect(markRect.overlaps(audioRect), isFalse);

          // Invariant 2: tapping "Volver a tu marca" jumps forward to furthest (15),
          // NEVER backward to the stale bookmark row (1)!
          await tester.tap(markBtn);
          await Future<void>.delayed(const Duration(milliseconds: 40));
          await tester.pumpAndSettle();
          expect(fakePlayer.currentIndex, 15);

          await tester.pumpWidget(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 17: swapping TTS voice invalidates ONLY audio files while preserving TOC, batches, and reading progress',
      (tester) async {
        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );
          final now = DateTime.utc(2026, 12, 26);

          const toc = [
            TocEntry(
              title: 'Chapter 1',
              level: 0,
              pageNumber: 1,
              startBatchIndex: 0,
              endBatchIndex: 4,
              source: 'headings',
            ),
            TocEntry(
              title: 'Chapter 2',
              level: 0,
              pageNumber: 10,
              startBatchIndex: 5,
              endBatchIndex: 9,
              source: 'headings',
            ),
          ];
          final book = BookRecord(
            id: 'book-voice-swap',
            title: 'Voice Swap Test',
            pdfLocalPath: '/tmp/vs.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            totalBatches: 10,
            completedBatches: 10,
            lastBatchIndex: 6,
            furthestBatchIndex: 7,
            tocEntries: toc,
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            for (var i = 0; i < 10; i++)
              AudioBatchRecord(
                bookId: book.id,
                batchIndex: i,
                chapterIndex: i < 5 ? 0 : 1,
                chapterTitle: i < 5 ? 'Chapter 1' : 'Chapter 2',
                localAudioPath: '/tmp/vs_$i.wav',
                durationSec: 4.5,
                status: 'done',
                previewText: 'Preserved paragraph $i.',
                pageNumber: i + 1,
                slicingVersion: 'v5-preserve-paragraphs',
              ),
          ]);

          // Swap voice from af_heart -> am_michael
          final updated = await appState.updateBookSettings(
            book,
            language: 'en',
            engine: TtsEngineOption.kokoroLocal,
            voice: 'am_michael',
          );

          // TOC, totalBatches, and reading progress MUST remain 100% intact!
          expect(updated.voice, 'am_michael');
          expect(updated.totalBatches, 10);
          expect(updated.completedBatches, 0);
          expect(updated.lastBatchIndex, 6);
          expect(updated.furthestBatchIndex, 7);
          expect(updated.tocEntries.length, 2);

          // Batches still exist with text, pages, and slicingVersion intact,
          // while ONLY audio paths/status were cleared!
          final batches = await db.listBatchesForBook(book.id);
          expect(batches.length, 10);
          expect(batches.every((b) => !b.isDone && b.localAudioPath == null), isTrue);
          expect(batches[6].previewText, 'Preserved paragraph 6.');
          expect(batches[6].pageNumber, 7);
          expect(batches[6].slicingVersion, 'v5-preserve-paragraphs');

          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 18: switching voice-cloning model in Gestionar mis voces persists choice and keeps existing voice samples',
      (tester) async {
        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final now = DateTime.utc(2026, 12, 26);

          // Pre-populate a saved voice profile with an existing EN sample.
          final sample = VoiceSampleRecord(
            id: 'vp-1_en',
            profileId: 'vp-1',
            language: 'en',
            wavPath: '/tmp/my_voice_en.wav',
            durationSec: 10.5,
            createdAt: now,
          );
          await db.upsertVoiceProfile(
            VoiceProfileRecord(
              id: 'vp-1',
              name: 'Mi Voz Natural',
              createdAt: now,
              samples: [sample],
            ),
          );
          await db.upsertVoiceSample(sample);

          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );
          await appState.refreshVoiceProfiles();

          expect(appState.pocketModelVariant, PocketModelVariant.sherpaFp32En);
          expect(appState.voiceProfiles.length, 1);

          await tester.pumpWidget(
            MaterialApp(
              home: VoiceProfilesScreen(appState: appState),
            ),
          );
          await tester.pumpAndSettle();

          // Existing voice profile is strictly 1-language (EN), shows its badge & EN-only motor section.
          expect(find.text('Mi Voz Natural'), findsOneWidget);
          expect(find.text('English · EN'), findsOneWidget);
          expect(find.text('Español · ES'), findsNothing);
          expect(find.text('MOTOR DE CLONACIÓN (EN)'), findsOneWidget);

          // Open the overflow menu and verify Exportar WAV is present.
          await tester.tap(find.byTooltip('Opciones del perfil'));
          await tester.pumpAndSettle();
          expect(find.text('Exportar WAV'), findsOneWidget);
          // Dismiss overflow menu.
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();

          // Open the profile's model dropdown: EN profile ONLY lists EN-compatible models (no ES-only FP32).
          await tester.tap(find.byType(DropdownButtonFormField<PocketModelVariant>));
          await tester.pumpAndSettle();
          expect(find.text(PocketModelVariant.kevinFp32Es.label), findsNothing);
          await tester.tap(find.text(PocketModelVariant.sherpaInt8En.label).last);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pumpAndSettle();

          // Persisted per-profile in SQLite voice_profiles (not global)!
          final reloaded = await db.getVoiceProfile('vp-1');
          expect(reloaded?.modelVariant, PocketModelVariant.sherpaInt8En.id);
          // Existing voice profile and its recorded sample remain 100% untouched!
          expect(appState.voiceProfiles.length, 1);
          expect(
            appState.voiceProfiles.first.modelVariant,
            PocketModelVariant.sherpaInt8En.id,
          );
          expect(appState.voiceProfiles.first.samples.length, 1);
          expect(
            appState.voiceProfiles.first.samples.first.wavPath,
            '/tmp/my_voice_en.wav',
          );

          await db.deleteVoiceProfile('vp-1');
          await tester.pumpWidget(const SizedBox.shrink());
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 19: legacy bilingual profile (ES + EN samples) auto-splits into 2 single-language profiles with zero sample loss',
      (tester) async {
        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final now = DateTime.utc(2026, 12, 26);

          // Simulate a pre-v0.8.14 profile holding BOTH ES and EN samples.
          await db.upsertVoiceProfile(
            VoiceProfileRecord(
              id: 'legacy-vp',
              name: 'Mi Voz',
              defaultLanguage: 'es',
              createdAt: now,
            ),
          );
          await db.upsertVoiceSample(
            VoiceSampleRecord(
              id: 'legacy-vp_es',
              profileId: 'legacy-vp',
              language: 'es',
              wavPath: '/tmp/legacy_es.wav',
              durationSec: 9.5,
              createdAt: now,
            ),
          );
          await db.upsertVoiceSample(
            VoiceSampleRecord(
              id: 'legacy-vp_en',
              profileId: 'legacy-vp',
              language: 'en',
              wavPath: '/tmp/legacy_en.wav',
              durationSec: 10.2,
              createdAt: now,
            ),
          );

          final profiles = await db.listVoiceProfiles();
          expect(profiles.length, 2);

          final esProfile = profiles.firstWhere((p) => p.effectiveLanguage == 'es');
          final enProfile = profiles.firstWhere((p) => p.effectiveLanguage == 'en');

          expect(esProfile.samples.length, 1);
          expect(esProfile.primarySample?.wavPath, '/tmp/legacy_es.wav');

          expect(enProfile.name, 'Mi Voz (EN)');
          expect(enProfile.modelVariant, PocketModelVariant.sherpaFp32En.id);
          expect(enProfile.samples.length, 1);
          expect(enProfile.primarySample?.wavPath, '/tmp/legacy_en.wav');

          for (final p in profiles) {
            await db.deleteVoiceProfile(p.id);
          }
        });
      },
    );

    testWidgets(
      'Flow 20: book retains multiple voices in background cache (Pocket TTS <-> Chatterbox) and restores instantly on switch back',
      (tester) async {
        await tester.runAsync(() async {
          final db = await _openInMemoryDb();
          final fakePlayer = _FakeAudioPlayer(asyncDelay: Duration.zero);
          final playerService = AudioPlayerService(db: db, player: fakePlayer);
          final appState = _BehavioralTestAppState(
            db: db,
            playerService: playerService,
          );
          final now = DateTime.utc(2026, 12, 26);

          // Create real temporary audio files so File(path).existsSync() passes.
          final tmpDir = await Directory.systemTemp.createTemp('reader_multivoice_');
          final albaFiles = [
            for (var i = 0; i < 3; i++)
              File('${tmpDir.path}/alba_$i.wav')..writeAsBytesSync([1, 2, 3, 4]),
          ];
          final chatterFiles = [
            for (var i = 0; i < 2; i++)
              File('${tmpDir.path}/chatter_$i.ogg')..writeAsBytesSync([5, 6, 7, 8]),
          ];

          final book = BookRecord(
            id: 'book-multi-voice',
            title: 'Multi Voice Cache Book',
            pdfLocalPath: '${tmpDir.path}/book.pdf',
            language: 'es',
            ttsEngine: TtsEngineOption.pocketPreset.id,
            voice: 'alba_casual',
            status: BookStatus.ready,
            totalBatches: 3,
            completedBatches: 3,
            lastBatchIndex: 1,
            createdAt: now,
            updatedAt: now,
          );
          await db.upsertBook(book);
          await db.upsertBatches([
            for (var i = 0; i < 3; i++)
              AudioBatchRecord(
                bookId: book.id,
                batchIndex: i,
                chapterIndex: 0,
                chapterTitle: 'Cap 1',
                localAudioPath: albaFiles[i].path,
                durationSec: 5.0 + i,
                status: 'done',
                previewText: 'Párrafo $i.',
              ),
          ]);

          // 1) Switch from Pocket TTS (Alba) -> Chatterbox (Colab): Alba's 3 batches are snapshotted!
          final onChatterbox = await appState.updateBookSettings(
            book,
            language: 'es',
            engine: TtsEngineOption.chatterbox,
            voice: '',
          );
          expect(onChatterbox.completedBatches, 0);
          expect(onChatterbox.ttsEngine, TtsEngineOption.chatterbox.id);

          // Simulate Chatterbox completing batches 0 and 1.
          for (var i = 0; i < 2; i++) {
            await db.markBatchCompleted(
              bookId: book.id,
              batchIndex: i,
              localAudioPath: chatterFiles[i].path,
              durationSec: 6.5,
              voiceKey: onChatterbox.voiceCacheKey,
            );
          }

          // 2) Switch BACK to Pocket TTS (Alba): all 3 Alba batches restore INSTANTLY!
          final backToAlba = await appState.updateBookSettings(
            onChatterbox,
            language: 'es',
            engine: TtsEngineOption.pocketPreset,
            voice: 'alba_casual',
          );
          expect(backToAlba.completedBatches, 3);
          expect(backToAlba.status, BookStatus.ready);
          final restoredAlba = await db.listBatchesForBook(book.id);
          expect(restoredAlba.every((b) => b.isDone), isTrue);
          expect(restoredAlba[1].localAudioPath, albaFiles[1].path);

          // 3) Switch BACK to Chatterbox: Chatterbox's 2 .ogg batches restore INSTANTLY!
          final backToChatter = await appState.updateBookSettings(
            backToAlba,
            language: 'es',
            engine: TtsEngineOption.chatterbox,
            voice: '',
          );
          expect(backToChatter.completedBatches, 2);
          final restoredChatter = await db.listBatchesForBook(book.id);
          expect(restoredChatter[0].isDone, isTrue);
          expect(restoredChatter[0].localAudioPath, chatterFiles[0].path);
          expect(restoredChatter[1].isDone, isTrue);
          expect(restoredChatter[2].isDone, isFalse);

          await tmpDir.delete(recursive: true);
          appState.dispose();
        });
      },
    );

    testWidgets(
      'Flow 21: PdfDebugPane auto-flips mid-batch on cross-page fragment and highlights continuation on Page N+1',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fakeRenderer = _FakePdfPageRenderer(pageCount: 5);
        final crossPageExtractor = _CrossPageWordLayoutExtractor();
        const spoken = [
          'The', 'expedition', 'crossed', 'the', 'frozen', 'river',
          'while', 'bright', 'stars', 'vanished', 'behind', 'the', 'ridge.',
        ];

        Widget buildPane(int activeWord) => MaterialApp(
          home: Scaffold(
            body: PdfDebugPane(
              pdfPath: '/tmp/cross.pdf',
              syncedPageNumber: 2,
              activeBatchIndex: 0,
              renderer: fakeRenderer,
              wordLayoutExtractor: crossPageExtractor,
              spokenWords: spoken,
              activeWordIndex: activeWord,
              isFullPdfMode: true,
            ),
          ),
        );

        // Start on Page 2 reading word 2 ("crossed") -> stays on Page 2.
        await tester.pumpWidget(buildPane(2));
        await tester.pumpAndSettle();
        expect(find.text('PDF Pág. 2/5'), findsOneWidget);

        // Advance activeWordIndex to word 8 ("stars", on Page 3) within the SAME batch!
        await tester.pumpWidget(buildPane(8));
        await tester.pumpAndSettle();
        expect(find.text('PDF Pág. 3/5'), findsOneWidget);

        // Rewind activeWordIndex back to word 1 ("expedition", on Page 2) -> flips back to Page 2!
        await tester.pumpWidget(buildPane(1));
        await tester.pumpAndSettle();
        expect(find.text('PDF Pág. 2/5'), findsOneWidget);
      },
    );
  });
}

class _CrossPageWordLayoutExtractor implements PdfWordLayoutExtractor {
  @override
  Future<PdfPageWordLayout?> extractPageWords(
    String pdfPath, {
    required int pageIndex,
  }) async {
    if (pageIndex == 1) {
      // Page 2 (0-based 1) ends with first half of cross-page sentence.
      return const PdfPageWordLayout(
        pageIndex: 1,
        pageWidth: 612,
        pageHeight: 792,
        words: [
          PdfWordBox(text: 'The', normLeft: 0.1, normTop: 0.88, normWidth: 0.05, normHeight: 0.02),
          PdfWordBox(text: 'expedition', normLeft: 0.16, normTop: 0.88, normWidth: 0.12, normHeight: 0.02),
          PdfWordBox(text: 'crossed', normLeft: 0.29, normTop: 0.88, normWidth: 0.09, normHeight: 0.02),
          PdfWordBox(text: 'the', normLeft: 0.39, normTop: 0.88, normWidth: 0.04, normHeight: 0.02),
          PdfWordBox(text: 'frozen', normLeft: 0.44, normTop: 0.88, normWidth: 0.08, normHeight: 0.02),
          PdfWordBox(text: 'river', normLeft: 0.53, normTop: 0.88, normWidth: 0.07, normHeight: 0.02),
        ],
      );
    }
    if (pageIndex == 2) {
      // Page 3 (0-based 2) starts with the continuation of the cross-page sentence.
      return const PdfPageWordLayout(
        pageIndex: 2,
        pageWidth: 612,
        pageHeight: 792,
        words: [
          PdfWordBox(text: 'while', normLeft: 0.1, normTop: 0.12, normWidth: 0.07, normHeight: 0.02),
          PdfWordBox(text: 'bright', normLeft: 0.18, normTop: 0.12, normWidth: 0.08, normHeight: 0.02),
          PdfWordBox(text: 'stars', normLeft: 0.27, normTop: 0.12, normWidth: 0.07, normHeight: 0.02),
          PdfWordBox(text: 'vanished', normLeft: 0.35, normTop: 0.12, normWidth: 0.1, normHeight: 0.02),
          PdfWordBox(text: 'behind', normLeft: 0.46, normTop: 0.12, normWidth: 0.08, normHeight: 0.02),
          PdfWordBox(text: 'the', normLeft: 0.55, normTop: 0.12, normWidth: 0.04, normHeight: 0.02),
          PdfWordBox(text: 'ridge.', normLeft: 0.60, normTop: 0.12, normWidth: 0.08, normHeight: 0.02),
        ],
      );
    }
    return null;
  }
}
