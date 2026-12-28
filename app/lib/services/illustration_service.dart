import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/illustrations/chapter_illustration_planner.dart';
import '../core/illustrations/illustration_model_manager.dart';
import '../core/illustrations/illustration_models.dart';
import '../data/db/reader_database.dart';
import '../data/models/book_models.dart';

/// Pluggable on-device image generation backend (e.g., `stable-diffusion.cpp`
/// MIT native JNI bridge using commercial `CreativeML OpenRAIL-M` weights).
abstract class OnDeviceIllustrationRenderer {
  Future<bool> isAvailable();

  /// Renders a 512×512 bookplate PNG to [outputPath] and returns [outputPath].
  Future<String> renderBookplate({
    required String modelPath,
    required String prompt,
    required String negativePrompt,
    required String outputPath,
    required IllustrationModelVariant model,
    required int seed,
  });
}

/// Default Android native `MethodChannel` bridge for `stable-diffusion.cpp`
/// (MIT) running commercial GGUF checkpoints locally on `arm64-v8a`.
class NativeStableDiffusionRenderer implements OnDeviceIllustrationRenderer {
  static const MethodChannel _channel = MethodChannel(
    'com.miaortizma.reader/sd_native',
  );

  @override
  Future<bool> isAvailable() async {
    try {
      final res = await _channel.invokeMethod<bool>('isAvailable');
      return res ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String> renderBookplate({
    required String modelPath,
    required String prompt,
    required String negativePrompt,
    required String outputPath,
    required IllustrationModelVariant model,
    required int seed,
  }) async {
    final result = await _channel.invokeMethod<String>('renderBookplate', {
      'modelPath': modelPath,
      'prompt': prompt,
      'negativePrompt': negativePrompt,
      'outputPath': outputPath,
      'modelId': model.id,
      'steps': model.defaultSteps,
      'resolution': model.resolution,
      'cfgScale': 6.5,
      'seed': seed,
      'nThreads': 6,
    });
    if (result == null || result.isEmpty) {
      throw StateError('El motor de ilustración local no devolvió una imagen.');
    }
    return result;
  }
}

/// Orchestrates whole-chapter illustration planning (min 0, max 3 per chapter)
/// and **strictly spoiler-free Just-In-Time (JIT)** rendering once the reader
/// finishes each planned paragraph.
class IllustrationService {
  IllustrationService({
    required this.db,
    OnDeviceIllustrationRenderer? renderer,
    IllustrationModelManager? modelManager,
    Future<Directory> Function()? docsDirProvider,
  }) : _renderer = renderer ?? NativeStableDiffusionRenderer(),
       _modelManager = modelManager ?? IllustrationModelManager(),
       _usesCustomRenderer = renderer != null,
       _docsDirProvider = docsDirProvider ?? getApplicationDocumentsDirectory;

  final ReaderDatabase db;
  final OnDeviceIllustrationRenderer _renderer;
  final IllustrationModelManager _modelManager;
  final bool _usesCustomRenderer;
  final Future<Directory> Function() _docsDirProvider;

  final _updatesController =
      StreamController<BookIllustrationRecord>.broadcast();
  Stream<BookIllustrationRecord> get updatesStream => _updatesController.stream;

  final Set<String> _inFlightKeys = <String>{};

  Future<bool> isRendererAvailable() => _renderer.isAvailable();

  /// Runs the whole-chapter visual moment planner ONCE when the reader enters
  /// [chapterIndex]. Persists 0..3 `planned` records (invisible until passed).
  Future<List<BookIllustrationRecord>> ensureChapterPlanned({
    required String bookId,
    required int chapterIndex,
    required List<AudioBatchRecord> chapterBatches,
    IllustrationStyle style = IllustrationStyle.woodcutEtching,
  }) async {
    if (chapterBatches.isEmpty) return const [];
    final alreadyPlanned = await db.hasPlannedChapterIllustrations(
      bookId,
      chapterIndex,
    );
    if (alreadyPlanned) {
      return db.listIllustrationsForChapter(bookId, chapterIndex);
    }

    final slices = chapterBatches
        .map(
          (b) => ChapterBatchSlice(
            batchIndex: b.batchIndex,
            chapterIndex: b.chapterIndex,
            text: b.fullText,
          ),
        )
        .toList();

    final planned = ChapterIllustrationPlanner.planChapter(
      bookId: bookId,
      chapterIndex: chapterIndex,
      chapterBatches: slices,
      style: style,
    );

    await db.saveChapterIllustrationPlan(
      bookId: bookId,
      chapterIndex: chapterIndex,
      illustrations: planned,
    );
    return planned;
  }

  /// Strictly spoiler-free JIT trigger: only renders a planned illustration
  /// AFTER the reader has passed its `batchIndex` (`completedThroughBatchIndex`).
  /// Never renders unread or currently-reading batches.
  Future<void> triggerJitForProgress({
    required String bookId,
    required int chapterIndex,
    required int activeBatchIndex,
    required int furthestBatchIndex,
    IllustrationModelVariant model = IllustrationModelVariant.tinySdOpenRail,
  }) async {
    final completedBoundary = activeBatchIndex > furthestBatchIndex
        ? activeBatchIndex
        : furthestBatchIndex;
    if (completedBoundary <= 0) return;

    final chapterItems = await db.listIllustrationsForChapter(
      bookId,
      chapterIndex,
    );
    // Strictly `< completedBoundary` so the user has FINISHED the paragraph
    // before any illustration renders or fades in (zero spoilers).
    final due = chapterItems.where(
      (item) =>
          item.status == IllustrationStatus.planned &&
          item.batchIndex < completedBoundary,
    );
    if (due.isEmpty) return;

    if (!await _renderer.isAvailable()) {
      return;
    }
    if (!_usesCustomRenderer && !await _modelManager.isModelReady(model)) {
      return;
    }

    for (final item in due) {
      unawaited(_renderSingle(item, model: model));
    }
  }

  Future<BookIllustrationRecord?> _renderSingle(
    BookIllustrationRecord item, {
    required IllustrationModelVariant model,
  }) async {
    final key = '${item.bookId}:${item.batchIndex}';
    if (_inFlightKeys.contains(key)) return null;
    _inFlightKeys.add(key);

    try {
      final generating = item.copyWith(
        status: IllustrationStatus.generating,
        clearError: true,
      );
      await db.upsertIllustration(generating);
      _emit(generating);

      final docsDir = await _docsDirProvider();
      final outDir = Directory(
        p.join(docsDir.path, 'books', item.bookId, 'illustrations'),
      );
      await outDir.create(recursive: true);
      final outPath = p.join(
        outDir.path,
        'ch${item.chapterIndex}_b${item.batchIndex.toString().padLeft(4, '0')}.png',
      );

      final style = IllustrationStyle.fromId(item.styleId);
      final seed = (item.bookId.hashCode ^ (item.batchIndex * 2654435761)) &
          0x7FFFFFFF;
      final modelPath = _usesCustomRenderer
          ? ''
          : await _modelManager.resolveModelPath(model);
      final savedPath = await _renderer.renderBookplate(
        modelPath: modelPath,
        prompt: item.scenePrompt,
        negativePrompt: style.negativePrompt,
        outputPath: outPath,
        model: model,
        seed: seed,
      );

      final done = generating.copyWith(
        status: IllustrationStatus.done,
        localImagePath: savedPath,
        clearError: true,
      );
      await db.upsertIllustration(done);
      _emit(done);
      return done;
    } catch (e) {
      final failed = item.copyWith(
        status: IllustrationStatus.error,
        errorMessage: e.toString(),
      );
      await db.upsertIllustration(failed);
      _emit(failed);
      return failed;
    } finally {
      _inFlightKeys.remove(key);
    }
  }

  Future<void> hideIllustration(BookIllustrationRecord item) async {
    final hidden = item.copyWith(status: IllustrationStatus.hidden);
    await db.upsertIllustration(hidden);
    _emit(hidden);
  }

  Future<void> regenerateIllustration(
    BookIllustrationRecord item, {
    required IllustrationStyle style,
    IllustrationModelVariant model = IllustrationModelVariant.tinySdOpenRail,
  }) async {
    if (!await _renderer.isAvailable()) return;
    final updated = item.copyWith(
      styleId: style.id,
      status: IllustrationStatus.planned,
      clearError: true,
    );
    await db.upsertIllustration(updated);
    await _renderSingle(updated, model: model);
  }

  void _emit(BookIllustrationRecord record) {
    if (!_updatesController.isClosed) {
      _updatesController.add(record);
    }
  }

  void dispose() {
    _updatesController.close();
  }
}
