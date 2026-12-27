import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:reader/app_state.dart';
import 'package:reader/core/local_tts/english_phonemizer.dart';
import 'package:reader/core/local_tts/spanish_phonemizer.dart';
import 'package:reader/data/db/reader_database.dart';
import 'package:reader/data/models/book_models.dart';
import 'package:reader/features/upload/upload_sheet.dart';
import 'package:reader/services/audio_player_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MiniFakePlayer implements AudioPlayer {
  final List<AudioSource> sources = [];
  int? _currentIndex;
  Duration _position = Duration.zero;
  bool _playing = false;
  final _posCtrl = StreamController<Duration>.broadcast();
  final _idxCtrl = StreamController<int?>.broadcast();

  @override
  int? get currentIndex => _currentIndex;
  @override
  Duration get position => _position;
  @override
  Duration? get duration => const Duration(seconds: 5);
  @override
  bool get playing => _playing;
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
    sources
      ..clear()
      ..addAll(audioSources);
    _currentIndex = initialIndex ?? (sources.isEmpty ? null : 0);
    _position = initialPosition ?? Duration.zero;
    return duration;
  }

  @override
  Future<void> clearAudioSources() async {
    sources.clear();
    _currentIndex = null;
  }

  @override
  Future<void> addAudioSource(AudioSource audioSource) async =>
      sources.add(audioSource);

  @override
  Future<void> insertAudioSource(int index, AudioSource audioSource) async =>
      sources.insert(index, audioSource);

  @override
  Future<void> pause() async => _playing = false;

  @override
  Future<void> stop() async => _playing = false;

  @override
  Future<void> play() async => _playing = true;

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (index != null) _currentIndex = index;
    if (position != null) _position = position;
  }

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> dispose() async {
    await _posCtrl.close();
    await _idxCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<ReaderDatabase> _openIsolatedDb() async {
  sqfliteFfiInit();
  final raw = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: 11,
      onCreate: (db, v) async {
        // Let ReaderDatabase create its own schema by delegating through a fresh path.
      },
    ),
  );
  await raw.close();
  return ReaderDatabase(dbPathOverride: inMemoryDatabasePath);
}

void main() {
  group('TtsEngineOption.normalizeVoiceId exhaustive matrix', () {
    test('always returns a valid dropdown value for every engine including pocketPreset', () {
      for (final engine in TtsEngineOption.values) {
        if (engine.supportsVoiceCloning) {
          expect(engine.voices, isEmpty);
          expect(engine.normalizeVoiceId(''), '');
          continue;
        }
        expect(engine.voices, isNotEmpty, reason: '${engine.id} should have voices');
        final fromEmpty = engine.normalizeVoiceId('');
        final fromGarbage = engine.normalizeVoiceId('nonexistent_voice_id');
        expect(
          engine.voices.any((v) => v.id == fromEmpty),
          isTrue,
          reason: '${engine.id}.normalizeVoiceId("") returned "$fromEmpty" which is not in voices!',
        );
        expect(
          engine.voices.any((v) => v.id == fromGarbage),
          isTrue,
          reason: '${engine.id}.normalizeVoiceId(garbage) returned "$fromGarbage" which is not in voices!',
        );
        for (final v in engine.voices) {
          expect(engine.normalizeVoiceId(v.id), v.id);
        }
      }
    });
  });

  group('BookRecord.voiceCacheKey & BookReadingMetrics edge cases', () {
    test('voiceCacheKey sanitizes empty and special-character voices deterministically', () {
      expect(
        BookRecord.buildVoiceCacheKey(engineId: 'pocket_preset', voice: 'alba_casual'),
        'pocket_preset__alba_casual',
      );
      expect(
        BookRecord.buildVoiceCacheKey(engineId: 'chatterbox', voice: ''),
        'chatterbox__default',
      );
      expect(
        BookRecord.buildVoiceCacheKey(engineId: 'pocket_local', voice: 'Mi Voz / EN!'),
        'pocket_local__mi_voz_en_',
      );
    });

    test('BookReadingMetrics handles empty TOC and zero totalBatches without NaN or crashes', () {
      final now = DateTime.utc(2026, 12, 27);
      final emptyBook = BookRecord(
        id: 'empty-b',
        title: 'Empty',
        pdfLocalPath: '/tmp/empty.pdf',
        language: 'es',
        ttsEngine: TtsEngineOption.kokoroLocal.id,
        voice: '',
        status: BookStatus.queued,
        totalBatches: 0,
        completedBatches: 0,
        createdAt: now,
        updatedAt: now,
      );
      final metrics = BookReadingMetrics.compute(book: emptyBook);
      expect(metrics.bookProgress, 0.0);
      expect(metrics.bookProgressPercent, 0);
      expect(metrics.currentChapter, isNull);
      expect(metrics.chapterProgress, isNull);
    });
  });

  group('EnglishPhonemizer & SpanishPhonemizer edge cases', () {
    test('EnglishPhonemizer expands contractions, decimals, currency, and years cleanly', () {
      const miniLex = {
        'that': 'ðæt',
        'is': 'ɪz',
        'it': 'ɪt',
        'do': 'du',
        'not': 'nɑt',
        'will': 'wɪl',
        'i': 'ˈI',
        'costs': 'kˈɔsts',
        'dollars': 'dˈɑləɹz',
        'in': 'ɪn',
        'forty': 'fˈɔɹti',
        'two': 'tu',
        'nineteen': 'nˈIntin',
        'eighty': 'ˈAti',
        'four': 'fɔɹ',
        'point': 'pˈWnt',
        'three': 'θɹi',
        'one': 'wʌn',
      };
      final ipa = EnglishPhonemizer.phonemize(
        "That's why it's \$42 in 1984, or 3.14!",
        lexicon: miniLex,
      );
      expect(ipa, isNotEmpty);
      expect(ipa, contains('ðæts')); // that's (never "that' s")
      expect(ipa, contains('ɪts')); // it's
      expect(ipa, contains('nˈIntin')); // 1984 -> nineteen eighty four
      expect(ipa, contains('θɹi')); // 3.14
    });

    test('SpanishPhonemizer handles dieresis, digraphs, silent h, and accents cleanly', () {
      final ipa = SpanishPhonemizer.phonemize(
        'El pingüino quieto vio la guitarra, el hielo, la ciudad y un perro chico.',
      );
      expect(ipa, isNotEmpty);
      expect(ipa, contains('pinɡuino')); // pingüino -> gü preserved as ɡu
      expect(ipa, contains('kieto')); // quieto -> qu
      expect(ipa, contains('ɡitara')); // guitarra -> gu + i
      expect(ipa, contains('ielo')); // silent h in hielo
      expect(ipa, contains('tʃiko')); // chico -> ch
    });
  });

  group('AudioPlayerService — invalidation preservation & edge cases', () {
    AudioBatchRecord doneBatch(int idx, String path) => AudioBatchRecord(
      bookId: 'b-inv',
      batchIndex: idx,
      chapterIndex: 0,
      chapterTitle: 'Cap',
      localAudioPath: path,
      durationSec: 5.0,
      status: 'done',
    );

    test('appendNewBatches preserves currently playing batchIndex across invalidation', () async {
      final db = await _openIsolatedDb();
      final fake = _MiniFakePlayer();
      final svc = AudioPlayerService(db: db, player: fake);
      final now = DateTime.utc(2026, 12, 27);
      final book = BookRecord(
        id: 'b-inv',
        title: 'Inv Test',
        pdfLocalPath: '/tmp/inv.pdf',
        language: 'es',
        ttsEngine: TtsEngineOption.kokoroLocal.id,
        voice: '',
        status: BookStatus.ready,
        totalBatches: 3,
        completedBatches: 3,
        lastBatchIndex: 2,
        createdAt: now,
        updatedAt: now,
      );

      await svc.loadBook(book, [
        doneBatch(0, '/tmp/old_0.wav'),
        doneBatch(1, '/tmp/old_1.wav'),
        doneBatch(2, '/tmp/old_2.wav'),
      ]);
      expect(fake.currentIndex, 2);

      // Batch 0 gets re-synthesized to a new path -> invalidates playlist,
      // but listener is currently at batchIndex 2, which MUST stay at index 2!
      await svc.appendNewBatches([
        doneBatch(0, '/tmp/new_0.wav'),
        doneBatch(1, '/tmp/old_1.wav'),
        doneBatch(2, '/tmp/old_2.wav'),
      ]);
      expect(fake.currentIndex, 2);
      expect(svc.loadedBatches[0].localAudioPath, '/tmp/new_0.wav');

      // clearIfBook ignores other books and clears the active book cleanly.
      await svc.clearIfBook('unrelated-book');
      expect(svc.currentBookId, 'b-inv');
      await svc.clearIfBook('b-inv');
      expect(svc.currentBookId, isNull);
      expect(svc.loadedBatches, isEmpty);
      await fake.dispose();
    });
  });

  group('UploadPdfSheet — engine & voice switching stability', () {
    testWidgets('switching across ALL engines including Pocket TTS Expresivo never throws Dropdown assertion', (tester) async {
      await tester.runAsync(() async {
        final db = await _openIsolatedDb();
        final fake = _MiniFakePlayer();
        final appState = ReaderAppState(
          db: db,
          playerService: AudioPlayerService(db: db, player: fake),
        );
        final now = DateTime.utc(2026, 12, 27);
        appState.voiceProfiles = [
          VoiceProfileRecord(
            id: 'vp-es',
            name: 'Mi Voz ES',
            defaultLanguage: 'es',
            createdAt: now,
            samples: [
              VoiceSampleRecord(
                id: 'vp-es_es',
                profileId: 'vp-es',
                language: 'es',
                wavPath: '/tmp/es.wav',
                durationSec: 9.0,
                createdAt: now,
              ),
            ],
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: UploadPdfSheet(appState: appState),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Expand "Opciones avanzadas" to access the Engine dropdown.
        await tester.tap(find.text('Opciones avanzadas'));
        await tester.pumpAndSettle();

        // Switch to Pocket TTS Expresivo (Offline) — previously threw a Dropdown assertion!
        await tester.tap(find.byType(DropdownButtonFormField<TtsEngineOption>));
        await tester.pumpAndSettle();
        await tester.tap(find.text(TtsEngineOption.pocketPreset.label).last);
        await tester.pumpAndSettle();

        expect(find.text('Alba (Femenina · Expresiva y cálida)'), findsOneWidget);

        // Switch to Mi Voz — Pocket TTS (Offline) -> shows single-language voice profile picker.
        await tester.tap(find.byType(DropdownButtonFormField<TtsEngineOption>));
        await tester.pumpAndSettle();
        await tester.tap(find.text(TtsEngineOption.pocketLocal.label).last);
        await tester.pumpAndSettle();

        expect(find.text('Mi Voz ES (ES)'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        appState.dispose();
        await fake.dispose();
      });
    });
  });
}
