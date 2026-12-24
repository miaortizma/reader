import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:reader/core/local_tts/local_pdf_processor.dart';
import 'package:reader/data/db/reader_database.dart';
import 'package:reader/data/models/book_models.dart';
import 'package:reader/services/audio_player_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _StressFakePlayer implements AudioPlayer {
  final List<AudioSource> _sources = [];
  int? _currentIndex;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(milliseconds: 3200);
  final _posCtrl = StreamController<Duration>.broadcast();
  final _idxCtrl = StreamController<int?>.broadcast();

  @override
  int? get currentIndex => _currentIndex;
  @override
  Duration get position => _position;
  @override
  Duration? get duration => _duration;
  @override
  Stream<Duration> get positionStream => _posCtrl.stream;
  @override
  Stream<int?> get currentIndexStream => _idxCtrl.stream;

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _sources
      ..clear()
      ..addAll(audioSources);
    _currentIndex = initialIndex ?? 0;
    _position = initialPosition ?? Duration.zero;
    _idxCtrl.add(_currentIndex);
    _posCtrl.add(_position);
    return _duration;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    await Future<void>.delayed(const Duration(milliseconds: 4));
    if (index != null) {
      if (index < 0 || index >= _sources.length) {
        throw RangeError.index(index, _sources, 'index');
      }
      _currentIndex = index;
      _idxCtrl.add(_currentIndex);
    }
    _position = position ?? Duration.zero;
    _posCtrl.add(_position);
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> clearAudioSources() async => _sources.clear();
  @override
  Future<void> dispose() async {
    await _posCtrl.close();
    await _idxCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('Pressure Test 1 — Adversarial Slicing Invariants & 300-Page Perf', () {
    test('enforces zero mid-word chops, zero tiny leftovers, and >=85% punctuation endings on adversarial EN + ES prose', () {
      const adversarialParagraphs = [
        // Spanish dialogue with em-dashes, honorifics, and decimals
        '—¿Qué dijiste? —preguntó el Dr. Ruiz mientras revisaba la Fig. 2 con 3.14 grados de inclinación. '
            'La Sra. Morales respondió con calma: «Todo está listo; sin embargo, debemos verificar cada detalle antes del amanecer». '
            'Nadie en el laboratorio se atrevió a interrumpirla.',
        // English sci-fi with kerning-healed names, contractions, initials, quotes, and long clauses
        'Dr. J. R. R. Tolkien and Prof. Yang Dong studied the U.S. observatory logs, e.g. the 1967 signal anomaly; '
            'although the interference looked random at first, the spectral pattern repeated every twelve minutes with uncanny precision, '
            'and when she whispered, "Wait! Don\'t touch the console!" every engineer froze in place. '
            'Tonight was different.',
        // Dense academic paragraph with semicolons, colons, and long subordinate clauses
        'In distributed storage systems, consensus protocols must tolerate both network partitions and sudden node crashes; '
            'consequently, designers carefully trade off write latency against read linearizability, '
            'because a single misconfigured quorum can silently diverge state across availability zones: '
            'this invariant must therefore be verified continuously under adversarial fault injection.',
      ];

      const maxChars = 220;
      const minChars = 70;
      final punctEndRe = RegExp(r'[.!?…;:—–,]["”’»)\]]*$');

      var totalChunks = 0;
      var punctEnded = 0;

      for (final para in adversarialParagraphs) {
        final chunks = LocalPdfProcessor.splitIntoTtsChunks(
          para,
          maxChars: maxChars,
          minChars: minChars,
        );
        expect(chunks, isNotEmpty);

        // Invariant 1: zero mid-word chops — exact word sequence preserved 1:1.
        final origWords = para.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
        final chunkWords = chunks
            .join(' ')
            .split(RegExp(r'\s+'))
            .where((w) => w.isNotEmpty)
            .toList();
        expect(chunkWords, origWords);

        for (final c in chunks) {
          totalChunks++;
          // Invariant 2: strict max bound (soft overflow buffer <= +32).
          expect(c.length, lessThanOrEqualTo(maxChars + 32));
          // Invariant 3: zero tiny leftover stubs when paragraph has > 1 chunk.
          if (chunks.length > 1) {
            expect(c.length, greaterThanOrEqualTo(30));
          }
          if (punctEndRe.hasMatch(c)) {
            punctEnded++;
          }
        }
      }

      // Invariant 4: >= 85% of chunks end cleanly on punctuation.
      final punctRatio = punctEnded / totalChunks;
      expect(punctRatio, greaterThanOrEqualTo(0.85));
    });

    test('parses and DP-slices a 300-page book within 1500ms with valid page numbers', () {
      final pages = List<String>.generate(
        300,
        (i) =>
            'Running Header Book Title\n'
            '${i % 20 == 0 ? 'CHAPTER ${(i ~/ 20) + 1}: THE LONG HORIZON\n' : ''}'
            'On page ${i + 1}, Dr. Elena Vance inspected the orbital telemetry array; '
            'although the sensors drifted slightly after solar noon, the calibration held steady across every channel. '
            'She noted the reading in Fig. ${i + 1} and moved on to the next corridor while\n'
            '${i + 1}',
      );

      final sw = Stopwatch()..start();
      final manifest = LocalPdfProcessor.preparePagesToManifest(
        rawPages: pages,
        chunksPerBatch: 1,
        maxChunkChars: 220,
      );
      sw.stop();

      expect(sw.elapsedMilliseconds, lessThan(1500));
      expect(manifest.pageCount, 300);
      expect(manifest.batches.length, greaterThan(200));
      for (final b in manifest.batches) {
        expect(b.pageNumber, inInclusiveRange(1, 300));
        expect(b.chunks.first.text.trim(), isNotEmpty);
      }
    });
  });

  group('Pressure Test 2 — Out-of-Order Multi-Chapter Surgical Splice', () {
    test('repeatedly splices 5 chapters out of order on a 20-chapter book without corrupting untouched chapters or TOC', () {
      var batches = <AudioBatchRecord>[];
      var toc = <TocEntry>[];
      var idx = 0;

      for (var ch = 0; ch < 20; ch++) {
        final start = idx;
        for (var k = 0; k < 5; k++) {
          batches.add(
            AudioBatchRecord(
              bookId: 'book-20ch',
              batchIndex: idx,
              chapterIndex: ch,
              chapterTitle: 'Chapter ${ch + 1}',
              localAudioPath: '/tmp/ch${ch}_b$k.wav',
              durationSec: 4.5,
              status: 'done',
              previewText: 'Legacy text ch $ch item $k.',
              pageNumber: ch * 5 + k + 1,
              slicingVersion: 'v1-legacy',
            ),
          );
          idx++;
        }
        toc.add(
          TocEntry(
            title: 'Chapter ${ch + 1}',
            level: 0,
            pageNumber: ch * 5 + 1,
            startBatchIndex: start,
            endBatchIndex: idx - 1,
            source: 'headings',
          ),
        );
      }

      // Splice out of order with varying replacement sizes (shrink, expand, 1-batch, 8-batch)
      final splicePlan = <(int ch, int newCount)>[
        (5, 8),
        (1, 2),
        (12, 1),
        (0, 7),
        (19, 3),
      ];
      final splicedChapters = <int>{};

      for (final (targetCh, newCount) in splicePlan) {
        splicedChapters.add(targetCh);
        final replacement = List<LocalBatch>.generate(
          newCount,
          (k) => LocalBatch(
            batchIndex: k,
            chapterIndex: targetCh,
            chapterTitle: 'Chapter ${targetCh + 1}',
            pageNumber: targetCh * 5 + 1,
            chunks: [
              LocalTextChunk(
                chunkIndex: k,
                chapterIndex: targetCh,
                text: 'Cohesive v3 text ch $targetCh item $k.',
                pageNumber: targetCh * 5 + 1,
              ),
            ],
          ),
        );

        final res = LocalPdfProcessor.spliceChapterBatches(
          bookId: 'book-20ch',
          existingBatches: batches,
          existingToc: toc,
          chapterIndex: targetCh,
          replacementChapterBatches: replacement,
        );
        expect(res.staleAudioPaths.length, 5);
        batches = res.batches;
        toc = res.tocEntries;

        // Verify strict contiguous batchIndex 0..N-1 after EVERY splice.
        for (var i = 0; i < batches.length; i++) {
          expect(batches[i].batchIndex, i);
        }

        // Verify every TOC entry matches its chapter's exact batch range.
        for (var ch = 0; ch < 20; ch++) {
          final chBatches = batches.where((b) => b.chapterIndex == ch).toList();
          expect(toc[ch].startBatchIndex, chBatches.first.batchIndex);
          expect(toc[ch].endBatchIndex, chBatches.last.batchIndex);
        }
      }

      // Final check: all 15 untouched chapters are 100% preserved; 5 spliced are v3 pending.
      for (var ch = 0; ch < 20; ch++) {
        final chBatches = batches.where((b) => b.chapterIndex == ch).toList();
        if (splicedChapters.contains(ch)) {
          expect(chBatches.every((b) => !b.isDone), isTrue);
          expect(
            chBatches.every(
              (b) => b.slicingVersion == LocalPdfProcessor.slicingVersion,
            ),
            isTrue,
          );
        } else {
          expect(chBatches.length, 5);
          expect(chBatches.every((b) => b.isDone), isTrue);
          expect(
            chBatches.every((b) => b.slicingVersion == 'v1-legacy'),
            isTrue,
          );
        }
      }
    });
  });

  group('Pressure Test 3 — Concurrent ±10s Seek Storm & Legacy DB v6 -> v9 Upgrade', () {
    test('rapid-fire concurrent +10s / -10s skips never deadlock or go out of bounds', () async {
      final db = ReaderDatabase(dbPathOverride: inMemoryDatabasePath);
      final fakePlayer = _StressFakePlayer();
      final service = AudioPlayerService(db: db, player: fakePlayer);
      final now = DateTime.utc(2026, 12, 24);

      final book = BookRecord(
        id: 'book-seek-storm',
        title: 'Seek Storm',
        pdfLocalPath: '/tmp/storm.pdf',
        language: 'en',
        ttsEngine: TtsEngineOption.kokoroLocal.id,
        voice: 'af_heart',
        status: BookStatus.ready,
        totalBatches: 25,
        completedBatches: 25,
        createdAt: now,
        updatedAt: now,
      );
      await db.upsertBook(book);
      final batches = List<AudioBatchRecord>.generate(
        25,
        (i) => AudioBatchRecord(
          bookId: book.id,
          batchIndex: i,
          chapterIndex: 0,
          chapterTitle: 'Cap 1',
          localAudioPath: '/tmp/s_$i.wav',
          durationSec: 3.2,
          status: 'done',
          previewText: 'Batch $i.',
        ),
      );
      await db.upsertBatches(batches);
      await service.loadBook(book, batches);

      // Fire 15 concurrent +10s skips WITHOUT awaiting between them.
      final forwardFutures = <Future<void>>[
        for (var i = 0; i < 15; i++) service.skipBy(const Duration(seconds: 10)),
      ];
      await Future.wait(forwardFutures);
      expect(fakePlayer.currentIndex, 24);

      // Fire 20 concurrent -10s skips WITHOUT awaiting between them.
      final backFutures = <Future<void>>[
        for (var i = 0; i < 20; i++) service.skipBy(const Duration(seconds: -10)),
      ];
      await Future.wait(backFutures);
      expect(fakePlayer.currentIndex, 0);
      expect(fakePlayer.position, Duration.zero);

      final persisted = (await db.getBook(book.id))!;
      expect(persisted.lastBatchIndex, 0);
      await service.dispose();
    });

    test('migrates a real legacy v6 SQLite database cleanly to v9 with zero data loss', () async {
      final tmpDir = await Directory.systemTemp.createTemp('reader_v6_mig_');
      addTearDown(() async {
        if (await tmpDir.exists()) {
          await tmpDir.delete(recursive: true);
        }
      });
      final dbPath = '${tmpDir.path}${Platform.pathSeparator}legacy_v6.db';
      final legacyDb = await openDatabase(
        dbPath,
        version: 6,
        onCreate: (db, _) async {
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
              furthest_batch_index INTEGER NOT NULL DEFAULT 0,
              furthest_position_ms INTEGER NOT NULL DEFAULT 0,
              last_read_at TEXT,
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
            CREATE TABLE bookmarks (
              id TEXT PRIMARY KEY,
              book_id TEXT NOT NULL,
              kind TEXT NOT NULL DEFAULT 'manual',
              batch_index INTEGER NOT NULL,
              position_ms INTEGER NOT NULL DEFAULT 0,
              label TEXT NOT NULL DEFAULT '',
              excerpt TEXT NOT NULL DEFAULT '',
              created_at TEXT NOT NULL,
              updated_at TEXT NOT NULL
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
      );

      final nowIso = DateTime.utc(2026, 12, 1).toIso8601String();
      await legacyDb.insert('books', {
        'id': 'legacy-book',
        'title': 'Old Book v6',
        'pdf_local_path': '/tmp/old.pdf',
        'status': 'ready',
        'total_batches': 1,
        'completed_batches': 1,
        'last_batch_index': 0,
        'furthest_batch_index': 0,
        'created_at': nowIso,
        'updated_at': nowIso,
      });
      await legacyDb.insert('audio_batches', {
        'book_id': 'legacy-book',
        'batch_index': 0,
        'chapter_index': 0,
        'chapter_title': 'Cap 1',
        'local_audio_path': '/tmp/old_0.wav',
        'duration_sec': 5.0,
        'status': 'done',
        'preview_text': 'Legacy sentence.',
      });
      await legacyDb.close();

      // Open with current ReaderDatabase (v9) -> must auto-migrate cleanly!
      final upgraded = ReaderDatabase(dbPathOverride: dbPath);
      final books = await upgraded.listBooks();
      expect(books.length, 1);
      expect(books.first.title, 'Old Book v6');

      final batches = await upgraded.listBatchesForBook('legacy-book');
      expect(batches.length, 1);
      expect(batches.first.slicingVersion, 'v1-legacy');
      expect(batches.first.pageNumber, 0);

      // New v8 voice_profiles table must be immediately usable after v6 -> v9 upgrade.
      await upgraded.upsertVoiceProfile(
        VoiceProfileRecord(
          id: 'vp-migrated',
          name: 'Migrated Voice',
          createdAt: DateTime.utc(2026, 12, 24),
        ),
      );
      expect((await upgraded.listVoiceProfiles()).length, 1);
      await (await upgraded.database).close();
    });
  });
}
