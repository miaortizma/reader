import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reader/core/illustrations/chapter_illustration_planner.dart';
import 'package:reader/core/illustrations/illustration_models.dart';
import 'package:reader/data/db/reader_database.dart';
import 'package:reader/data/models/book_models.dart';
import 'package:reader/services/illustration_service.dart';
import 'package:sqflite_common_ffi/sqflite_common_ffi.dart';

class _FakeOnDeviceRenderer implements OnDeviceIllustrationRenderer {
  _FakeOnDeviceRenderer({this.available = true});

  final bool available;
  final List<String> renderedPrompts = [];

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<String> renderBookplate({
    required String modelPath,
    required String prompt,
    required String negativePrompt,
    required String outputPath,
    required IllustrationModelVariant model,
    required int seed,
  }) async {
    renderedPrompts.add(prompt);
    final file = File(outputPath);
    await file.parent.create(recursive: true);
    // Write a tiny valid 1x1 PNG signature for persistence verification.
    await file.writeAsBytes(const [
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    ], flush: true);
    return outputPath;
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('ChapterIllustrationPlanner — Whole-Chapter 0..3 Decision Model', () {
    test('returns 0 illustrations for a pure dialogue / dry chapter', () {
      final slices = List.generate(
        12,
        (i) => ChapterBatchSlice(
          batchIndex: i,
          chapterIndex: 0,
          text:
              '"Did you check the report?" he asked. "Yes, I told them yesterday," '
              'she replied quietly and nodded again.',
        ),
      );

      final planned = ChapterIllustrationPlanner.planChapter(
        bookId: 'b1',
        chapterIndex: 0,
        chapterBatches: slices,
      );

      expect(planned, isEmpty);
    });

    test('caps at 3 globally best, spaced moments across a vivid chapter', () {
      final slices = <ChapterBatchSlice>[
        const ChapterBatchSlice(
          batchIndex: 0,
          chapterIndex: 1,
          text: 'Chapter One: The Citadel',
        ),
        for (var i = 1; i <= 20; i++)
          ChapterBatchSlice(
            batchIndex: i,
            chapterIndex: 1,
            text: (i == 3 || i == 9 || i == 14 || i == 19)
                ? 'Beneath the crimson sunset, the ancient obsidian citadel rose above '
                    'the misty valley while silver starlight shimmered across the vast '
                    'ocean horizon and glowing lanterns lined the towering stone bridge.'
                : 'They walked along the path discussing the schedule for the week '
                    'and reviewing the ordinary logistics of the journey ahead.',
          ),
      ];

      final planned = ChapterIllustrationPlanner.planChapter(
        bookId: 'b1',
        chapterIndex: 1,
        chapterBatches: slices,
        style: IllustrationStyle.watercolorWash,
      );

      expect(planned.length, 3);
      expect(
        planned.every((p) => p.status == IllustrationStatus.planned),
        isTrue,
      );
      expect(
        planned.every((p) => p.styleId == IllustrationStyle.watercolorWash.id),
        isTrue,
      );
      // Verify strictly ascending order and spacing >= 4 batches apart.
      for (var i = 1; i < planned.length; i++) {
        expect(planned[i].batchIndex - planned[i - 1].batchIndex, greaterThanOrEqualTo(4));
      }
    });

    test('supports bilingual Spanish vivid scenes cleanly', () {
      final slices = const [
        ChapterBatchSlice(batchIndex: 0, chapterIndex: 2, text: 'Capítulo 2'),
        ChapterBatchSlice(
          batchIndex: 1,
          chapterIndex: 2,
          text:
              'Bajo el cielo oscuro y las estrellas plateadas, la antigua fortaleza '
              'de cristal brillaba sobre la montaña mientras la niebla dorada cubría '
              'el río y el puente de piedra al amanecer.',
        ),
      ];

      final planned = ChapterIllustrationPlanner.planChapter(
        bookId: 'b2',
        chapterIndex: 2,
        chapterBatches: slices,
      );

      expect(planned.length, 1);
      expect(planned.first.batchIndex, 1);
      expect(planned.first.scenePrompt, contains('bookplate'));
    });
  });

  group('IllustrationService — Strictly Spoiler-Free JIT + DB v12', () {
    test('plans once per chapter and renders ONLY after reader passes batchIndex', () async {
      final tmpDir = Directory.systemTemp.createTempSync('reader_illust_test_');
      final db = ReaderDatabase(dbPathOverride: '${tmpDir.path}/test.db');
      final renderer = _FakeOnDeviceRenderer(available: true);
      final service = IllustrationService(
        db: db,
        renderer: renderer,
        docsDirProvider: () async => tmpDir,
      );

      try {
        final now = DateTime.now().toUtc();
        await db.upsertBook(
          BookRecord(
            id: 'book-illust-1',
            title: 'Illustrated Novel',
            pdfLocalPath: '${tmpDir.path}/novel.pdf',
            language: 'en',
            ttsEngine: TtsEngineOption.kokoroLocal.id,
            voice: 'af_heart',
            status: BookStatus.ready,
            createdAt: now,
            updatedAt: now,
          ),
        );

        final batches = [
          AudioBatchRecord(
            bookId: 'book-illust-1',
            batchIndex: 0,
            chapterIndex: 0,
            chapterTitle: 'Cap 1',
            previewText: 'Chapter One',
            status: 'done',
          ),
          AudioBatchRecord(
            bookId: 'book-illust-1',
            batchIndex: 1,
            chapterIndex: 0,
            chapterTitle: 'Cap 1',
            previewText:
                'Beneath the golden twilight, a towering crystal cathedral stood beside '
                'the misty river while glowing lanterns reflected across the calm water '
                'under a vast sky of silver stars.',
            status: 'done',
          ),
          AudioBatchRecord(
            bookId: 'book-illust-1',
            batchIndex: 2,
            chapterIndex: 0,
            chapterTitle: 'Cap 1',
            previewText: 'He continued walking quietly through the empty corridor.',
            status: 'done',
          ),
        ];

        // 1. Entering Chapter 0 plans the whole chapter ONCE.
        final planned = await service.ensureChapterPlanned(
          bookId: 'book-illust-1',
          chapterIndex: 0,
          chapterBatches: batches,
        );
        expect(planned.length, 1);
        expect(planned.first.batchIndex, 1);
        expect(planned.first.status, IllustrationStatus.planned);
        expect(renderer.renderedPrompts, isEmpty);

        // 2. While reader is ON batch 1 (not finished yet), ZERO spoilers: do NOT render!
        await service.triggerJitForProgress(
          bookId: 'book-illust-1',
          chapterIndex: 0,
          activeBatchIndex: 1,
          furthestBatchIndex: 1,
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(renderer.renderedPrompts, isEmpty);

        // 3. Once reader advances PAST batch 1 (onto batch 2), JIT renders batch 1!
        await service.triggerJitForProgress(
          bookId: 'book-illust-1',
          chapterIndex: 0,
          activeBatchIndex: 2,
          furthestBatchIndex: 2,
        );
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(renderer.renderedPrompts.length, 1);
        final stored = await db.listIllustrationsForBook('book-illust-1');
        expect(stored.length, 1);
        expect(stored.first.status, IllustrationStatus.done);
        expect(File(stored.first.localImagePath!).existsSync(), isTrue);

        // 4. Hiding persists cleanly.
        await service.hideIllustration(stored.first);
        final afterHide = await db.listIllustrationsForBook('book-illust-1');
        expect(afterHide.first.status, IllustrationStatus.hidden);
      } finally {
        service.dispose();
        await (await db.database).close();
        if (tmpDir.existsSync()) {
          tmpDir.deleteSync(recursive: true);
        }
      }
    });
  });
}
