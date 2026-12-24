import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader/app_state.dart';
import 'package:reader/data/db/reader_database.dart';
import 'package:reader/data/models/book_models.dart';
import 'package:reader/features/player/player_screen.dart';
import 'package:reader/main.dart';
import 'package:reader/services/audio_player_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _PreviewAudioPlayer implements AudioPlayer {
  final List<AudioSource> _sources = [];
  int? _currentIndex = 0;
  Duration _position = const Duration(milliseconds: 2200);
  final Duration _duration = const Duration(seconds: 6);
  final _posController = StreamController<Duration>.broadcast();
  final _idxController = StreamController<int?>.broadcast();
  final _stateController = StreamController<PlayerState>.broadcast();

  @override
  bool get playing => true;
  @override
  Duration get position => _position;
  @override
  Duration? get duration => _duration;
  @override
  int? get currentIndex => _currentIndex;
  @override
  double get speed => 1.0;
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
    _sources
      ..clear()
      ..addAll(children);
    _currentIndex = initialIndex ?? 0;
    _position = initialPosition ?? const Duration(milliseconds: 2200);
    _idxController.add(_currentIndex);
    _posController.add(_position);
    _stateController.add(PlayerState(true, ProcessingState.ready));
    return _duration;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (index != null) _currentIndex = index;
    if (position != null) _position = position;
    _idxController.add(_currentIndex);
    _posController.add(_position);
  }

  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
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

class _PreviewAppState extends ReaderAppState {
  _PreviewAppState({required super.db, required super.playerService});
  @override
  Future<void> initialize() async {
    isLoading = false;
    localKokoroReady = true;
    books = await db.listBooks();
    notifyListeners();
  }

  @override
  Future<({List<AudioBatchRecord> batches, List<TocEntry> tocEntries})>
      ensureBookOutline(BookRecord book) async {
    return (
      batches: await db.listBatchesForBook(book.id),
      tocEntries: book.tocEntries,
    );
  }
}

Future<void> _loadRealFontsIfAvailable() async {
  Future<void> tryLoad(String family, List<String> candidates) async {
    for (final path in candidates) {
      final f = File(path);
      if (f.existsSync()) {
        final bytes = await f.readAsBytes();
        final loader = FontLoader(family)
          ..addFont(Future.value(ByteData.sublistView(bytes)));
        await loader.load();
        return;
      }
    }
  }

  await tryLoad('Roboto', [
    r'C:\Windows\Fonts\segoeui.ttf',
    r'C:\Windows\Fonts\arial.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  ]);
  await tryLoad('serif', [
    r'C:\Windows\Fonts\georgia.ttf',
    r'C:\Windows\Fonts\times.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf',
  ]);
}

Future<ReaderDatabase> _openPreviewDb() async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: 4,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE books (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            pdf_local_path TEXT NOT NULL,
            language TEXT NOT NULL DEFAULT 'en',
            tts_engine TEXT NOT NULL DEFAULT 'kokoro_local',
            voice TEXT NOT NULL DEFAULT 'af_heart',
            status TEXT NOT NULL DEFAULT 'ready',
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
            status TEXT NOT NULL DEFAULT 'done',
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
        await db.execute('''
          CREATE TABLE app_prefs (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
      },
    ),
  );
  return ReaderDatabase(database: db);
}

Future<void> _captureBoundaryToPng(
  GlobalKey boundaryKey,
  File outFile,
) async {
  final boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: 1.5);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  await outFile.parent.create(recursive: true);
  await outFile.writeAsBytes(data!.buffer.asUint8List());
  image.dispose();
}

void main() {
  testWidgets(
    'Visual Theme Preview Renderer — captures Light, Sepia, Dark, and AMOLED screens for human taste inspection',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.runAsync(() async {
        await _loadRealFontsIfAvailable();
      });

      final outDir = Directory('../build/theme_previews');
      final themes = [
        AppThemeOption.light,
        AppThemeOption.sepia,
        AppThemeOption.dark,
        AppThemeOption.amoled,
      ];

      await tester.runAsync(() async {
        final db = await _openPreviewDb();
        final fakePlayer = _PreviewAudioPlayer();
        final playerService = AudioPlayerService(db: db, player: fakePlayer);
        final now = DateTime.utc(2026, 12, 23);
        final book = BookRecord(
          id: 'preview-book',
          title: 'The Three-Body Problem',
          pdfLocalPath: '/tmp/tb.pdf',
          language: 'en',
          ttsEngine: TtsEngineOption.kokoroLocal.id,
          voice: 'af_heart',
          status: BookStatus.ready,
          totalBatches: 3,
          completedBatches: 3,
          lastBatchIndex: 1,
          lastPositionMs: 2200,
          tocEntries: const [
            TocEntry(
              title: 'Chapter 1: Silent Spring',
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
        await db.upsertBatches(const [
          AudioBatchRecord(
            bookId: 'preview-book',
            batchIndex: 0,
            chapterIndex: 0,
            chapterTitle: 'Chapter 1: Silent Spring',
            localAudioPath: '/tmp/p0.wav',
            durationSec: 5.0,
            status: 'done',
            previewText:
                'The Red Union had been fighting a fierce battle along the edge of the campus since dawn.',
            chunkTimings: [
              ChunkTiming(
                startSec: 0,
                endSec: 5,
                text:
                    'The Red Union had been fighting a fierce battle along the edge of the campus since dawn.',
              ),
            ],
          ),
          AudioBatchRecord(
            bookId: 'preview-book',
            batchIndex: 1,
            chapterIndex: 0,
            chapterTitle: 'Chapter 1: Silent Spring',
            localAudioPath: '/tmp/p1.wav',
            durationSec: 6.0,
            status: 'done',
            previewText:
                'Ye Wenjie stood beneath the towering radar dish and watched the autumn clouds drift across the ridge.',
            chunkTimings: [
              ChunkTiming(
                startSec: 0,
                endSec: 6,
                text:
                    'Ye Wenjie stood beneath the towering radar dish and watched the autumn clouds drift across the ridge.',
              ),
            ],
          ),
          AudioBatchRecord(
            bookId: 'preview-book',
            batchIndex: 2,
            chapterIndex: 0,
            chapterTitle: 'Chapter 1: Silent Spring',
            localAudioPath: '/tmp/p2.wav',
            durationSec: 5.0,
            status: 'done',
            previewText:
                'In the distance, the pine forest faded into a pale mist that smelled of rain and iron.',
            chunkTimings: [
              ChunkTiming(
                startSec: 0,
                endSec: 5,
                text:
                    'In the distance, the pine forest faded into a pale mist that smelled of rain and iron.',
              ),
            ],
          ),
        ]);

        final appState = _PreviewAppState(
          db: db,
          playerService: playerService,
        );
        await appState.initialize();

        for (final theme in themes) {
          appState.setAppTheme(theme);

          // 1. Library screen in this theme
          final libKey = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: libKey,
              child: ReaderApp(appState: appState),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          await _captureBoundaryToPng(
            libKey,
            File('${outDir.path}/library_${theme.id}.png'),
          );

          // 2. Player screen with active karaoke word highlight in this theme
          final playerKey = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: playerKey,
              child: ReaderApp(
                appState: appState,
                homeOverride: PlayerScreen(appState: appState, book: book),
              ),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 80));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          await fakePlayer.seek(const Duration(milliseconds: 2200), index: 1);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          await _captureBoundaryToPng(
            playerKey,
            File('${outDir.path}/player_${theme.id}.png'),
          );
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await Future<void>.delayed(const Duration(milliseconds: 20));
        appState.dispose();
      });

      for (final theme in themes) {
        expect(File('${outDir.path}/library_${theme.id}.png').existsSync(), isTrue);
        expect(File('${outDir.path}/player_${theme.id}.png').existsSync(), isTrue);
      }
    },
  );
}
