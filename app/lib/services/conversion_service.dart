import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/colab/colab_models.dart';
import '../core/colab/file_client.dart';
import '../core/colab/mcp_client.dart';
import '../core/colab/runtime_manager.dart';
import '../core/local_tts/kokoro_model_manager.dart';
import '../core/local_tts/local_kokoro_tts_service.dart';
import '../core/local_tts/local_pdf_processor.dart';
import '../core/local_tts/local_pocket_tts_service.dart';
import '../core/local_tts/local_zipvoice_tts_service.dart';
import '../core/local_tts/pocket_model_manager.dart';
import '../core/system/wakelock_coordinator.dart';
import '../data/db/reader_database.dart';
import '../data/models/book_models.dart';

class ConversionProgress {
  const ConversionProgress({
    required this.bookId,
    required this.stage,
    required this.completedBatches,
    required this.totalBatches,
    this.runtimeName,
    this.error,
  });

  final String bookId;
  final String stage;
  final int completedBatches;
  final int totalBatches;
  final String? runtimeName;
  final String? error;

  double get fraction =>
      totalBatches <= 0 ? 0.0 : (completedBatches / totalBatches).clamp(0.0, 1.0);
}

/// Orchestrates end-to-end PDF -> Colab GPU TTS -> local offline `.ogg` audio batches
/// with batch-level checkpointing, safe runtime ownership, and automatic GPU teardown.
class ConversionService {
  ConversionService({
    required this._db,
    required ColabMcpClient mcpClient,
    required this._runtimeManager,
    KokoroModelManager? kokoroModelManager,
    LocalKokoroTtsService? localKokoroService,
    PocketModelManager? pocketModelManager,
    LocalPocketTtsService? localPocketService,
    LocalZipVoiceTtsService? localZipVoiceService,
    Future<String> Function(String assetPath)? assetLoader,
    Future<Directory> Function()? docsDirProvider,
  }) : _mcp = mcpClient,
       _kokoroModelManager = kokoroModelManager ?? KokoroModelManager(),
       _localKokoroService = localKokoroService ?? LocalKokoroTtsService(),
       _pocketModelManager = pocketModelManager ?? PocketModelManager(),
       _localPocketService = localPocketService ?? LocalPocketTtsService(),
       _localZipVoiceService =
           localZipVoiceService ?? LocalZipVoiceTtsService(),
       _assetLoader = assetLoader ?? rootBundle.loadString,
       _docsDirProvider = docsDirProvider ?? getApplicationDocumentsDirectory;

  final ReaderDatabase _db;
  final ColabMcpClient _mcp;
  final ColabRuntimeManager _runtimeManager;
  final KokoroModelManager _kokoroModelManager;
  final LocalKokoroTtsService _localKokoroService;
  final PocketModelManager _pocketModelManager;
  final LocalPocketTtsService _localPocketService;
  final LocalZipVoiceTtsService _localZipVoiceService;
  final Future<String> Function(String assetPath) _assetLoader;
  final Future<Directory> Function() _docsDirProvider;

  final _progressController = StreamController<ConversionProgress>.broadcast();
  Stream<ConversionProgress> get progressStream => _progressController.stream;

  bool _cancelRequested = false;
  bool _isRunning = false;
  String? _activeBookId;
  int? _priorityBatchIndex;

  bool get isRunning => _isRunning;
  String? get activeBookId => _activeBookId;

  void requestCancel() {
    _cancelRequested = true;
  }

  /// Dynamically reprioritizes the active conversion queue so the requested
  /// [batchIndex] (and subsequent batches) are synthesized immediately next.
  bool prioritizeBatch(String bookId, int batchIndex) {
    if (!_isRunning || _activeBookId != bookId) return false;
    _priorityBatchIndex = batchIndex;
    return true;
  }

  Future<void> convertBook(
    BookRecord book, {
    bool autoDeleteRuntimeWhenDone = true,
    int startFromBatchIndex = 0,
  }) async {
    if (_isRunning) {
      if (_activeBookId == book.id) {
        _priorityBatchIndex = startFromBatchIndex;
        return;
      }
      throw StateError('Ya hay una conversión en curso.');
    }
    _isRunning = true;
    _activeBookId = book.id;
    _priorityBatchIndex = null;
    _cancelRequested = false;

    final engineOption = TtsEngineOption.fromId(book.ttsEngine);
    if (engineOption.isLocal) {
      await _convertBookLocally(
        book,
        engineOption,
        startFromBatchIndex: startFromBatchIndex,
      );
      return;
    }

    String? ownedRuntimeName;
    var currentBook = book.copyWith(
      status: BookStatus.preparing,
      clearError: true,
    );
    await _db.updateBookMetadataPreservingCheckpoint(currentBook);
    _emit(currentBook, 'Aprovisionando GPU en Google Colab...');

    try {
      await _safeEnableWakelock();

      // 1. Provision or reuse strictly Reader-owned GPU runtime.
      final runtime = await _runtimeManager.acquireGpuRuntime();
      ownedRuntimeName = runtime.name;
      final session = _runtimeManager.sessionNameFor(runtime.name);
      final initialConn = runtime.connectionInfo ??
          (await _mcp.getRuntime(runtime.name)).connectionInfo;
      if (initialConn == null) {
        throw ColabMcpException('Colab no devolvió ConnectionInfo para el runtime.');
      }

      final fileClient = ColabFileClient(
        initialConnectionInfo: initialConn,
        onRefreshConnectionInfo: () async {
          final refreshed = await _mcp.getRuntime(runtime.name);
          if (refreshed.connectionInfo == null) {
            throw ColabMcpException('No se pudo renovar ConnectionInfo.');
          }
          return refreshed.connectionInfo!;
        },
      );

      // 2. Bootstrap Python dependencies and remote workspace once per runtime.
      _emit(
        currentBook,
        'Preparando entorno (${engineOption.label}) en ${runtime.runtimeSpec?.accelerator ?? "GPU"}...',
        runtimeName: ownedRuntimeName,
      );
      await _runBootstrap(
        session: session,
        bookId: currentBook.id,
        engineOption: engineOption,
      );

      // 3. Upload worker Python scripts + PDF via streaming 6 MB chunks.
      _emit(
        currentBook,
        'Subiendo PDF y scripts a Colab...',
        runtimeName: ownedRuntimeName,
      );
      final pdfPreparePy =
          await _assetLoader('assets/colab_worker/pdf_prepare.py');
      final ttsRunnerPy =
          await _assetLoader('assets/colab_worker/tts_runner.py');
      await fileClient.uploadTextFile(
        'content/reader/worker/pdf_prepare.py',
        pdfPreparePy,
      );
      await fileClient.uploadTextFile(
        'content/reader/worker/tts_runner.py',
        ttsRunnerPy,
      );

      final remoteJobDir = 'content/reader/jobs/${currentBook.id}';
      final remotePdfPath = '$remoteJobDir/book.pdf';
      await fileClient.uploadBinaryFile(
        remotePdfPath,
        File(currentBook.pdfLocalPath),
      );

      // 4. Extract text, clean headers/footers, check for scanned PDF, and create batches.
      _emit(
        currentBook,
        'Extrayendo texto y dividiendo capítulos...',
        runtimeName: ownedRuntimeName,
      );
      final prepCode = '''
import sys
sys.path.insert(0, "/content/reader/worker")
import pdf_prepare
pdf_prepare.prepare_pdf_job(
    pdf_path="/$remotePdfPath",
    output_dir="/$remoteJobDir",
    job_id=${jsonEncode(currentBook.id)},
    title=${jsonEncode(currentBook.title)},
    language=${jsonEncode(currentBook.language)},
)
''';
      final prepRes = await _mcp.executeCode(session: session, code: prepCode);
      if (prepRes.hasError) {
        throw ColabMcpException('Error al preparar PDF: ${prepRes.errorMessage}');
      }
      final manifestSummary = prepRes.extractMarkedJson();
      if (manifestSummary == null) {
        throw ColabMcpException(
          'No se recibió manifiesto estructurado de pdf_prepare.py.',
        );
      }
      if (manifestSummary['ok'] != true) {
        final msg = manifestSummary['message'] as String? ??
            'No se pudo extraer texto del PDF.';
        throw ColabMcpException(
          msg,
          errorCode: manifestSummary['error_code'] as String?,
        );
      }

      final detectedLang =
          manifestSummary['language'] as String? ?? currentBook.language;
      final resolvedVoice = currentBook.voice.isNotEmpty
          ? currentBook.voice
          : engineOption.defaultVoiceFor(detectedLang);
      final remoteBatches =
          (manifestSummary['batches'] as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>()
              .toList();

      // Preserve already completed local batches when resuming an interrupted book.
      final existingBatches = await _db.listBatchesForBook(currentBook.id);
      final existingByIndex = {
        for (final b in existingBatches) b.batchIndex: b,
      };
      final mergedBatches = remoteBatches.map((raw) {
        final idx = raw['batch_index'] as int;
        final prev = existingByIndex[idx];
        if (prev != null && prev.isDone && File(prev.localAudioPath!).existsSync()) {
          return prev;
        }
        return AudioBatchRecord(
          bookId: currentBook.id,
          batchIndex: idx,
          chapterIndex: (raw['chapter_index'] as int?) ?? 0,
          chapterTitle: raw['chapter_title'] as String? ?? 'Capítulo',
          previewText: raw['preview_text'] as String? ?? '',
          status: 'pending',
        );
      }).toList();
      await _db.upsertBatches(mergedBatches);

      var completedCount = mergedBatches.where((b) => b.isDone).length;
      currentBook = currentBook.copyWith(
        language: detectedLang,
        voice: resolvedVoice,
        status: BookStatus.converting,
        totalBatches: mergedBatches.length,
        completedBatches: completedCount,
      );
      await _db.updateBookMetadataPreservingCheckpoint(currentBook);

      // 5. Synthesize pending batches one by one (progressive playback after batch 0).
      final docsDir = await _docsDirProvider();
      final colabVoiceKey = currentBook.voiceCacheKey;
      final localAudioDir = Directory(
        p.join(docsDir.path, 'books', currentBook.id, 'audio', colabVoiceKey),
      );
      await localAudioDir.create(recursive: true);

      final orderedBatches = _orderFromBatchIndex(
        mergedBatches,
        startFromBatchIndex,
      );
      for (final batch in orderedBatches) {
        if (batch.isDone) continue;
        if (_cancelRequested) {
          currentBook = currentBook.copyWith(status: BookStatus.paused);
          await _db.updateBookMetadataPreservingCheckpoint(currentBook);
          _emit(currentBook, 'Conversión pausada por el usuario.');
          return;
        }

        _emit(
          currentBook,
          'Sintetizando lote ${batch.batchIndex + 1}/${mergedBatches.length} (${batch.chapterTitle})...',
          runtimeName: ownedRuntimeName,
        );

        final synthCode = '''
import sys
sys.path.insert(0, "/content/reader/worker")
import tts_runner
tts_runner.synthesize_batch(
    job_dir="/$remoteJobDir",
    batch_index=${batch.batchIndex},
    engine_name=${jsonEncode(currentBook.ttsEngine)},
    voice=${jsonEncode(resolvedVoice)},
    language=${jsonEncode(detectedLang)},
)
''';
        final synthRes = await _mcp.executeCode(
          session: session,
          code: synthCode,
        );
        if (synthRes.hasError) {
          throw ColabMcpException(
            'Error sintetizando lote ${batch.batchIndex}: ${synthRes.errorMessage}',
          );
        }

        final synthJson = synthRes.extractMarkedJson();
        if (synthJson == null || synthJson['ok'] != true) {
          throw ColabMcpException(
            'Salida inesperada en lote ${batch.batchIndex}.',
          );
        }

        final remoteAudioPath = synthJson['remote_path'] as String;
        final durationSec = ((synthJson['duration_sec'] as num?) ?? 0).toDouble();
        final fileName =
            'batch_${batch.batchIndex.toString().padLeft(4, '0')}.ogg';
        final localAudioFile = File(p.join(localAudioDir.path, fileName));

        final rawTimings =
            (synthJson['chunk_timings'] as List<dynamic>? ?? const [])
                .whereType<Map<String, dynamic>>()
                .map(ChunkTiming.fromJson)
                .toList();

        await fileClient.downloadBinaryFile(remoteAudioPath, localAudioFile);
        await _db.markBatchCompleted(
          bookId: currentBook.id,
          batchIndex: batch.batchIndex,
          localAudioPath: localAudioFile.path,
          durationSec: durationSec,
          chunkTimings: rawTimings,
          voiceKey: colabVoiceKey,
        );

        completedCount++;
        currentBook = currentBook.copyWith(
          completedBatches: completedCount,
          status: completedCount >= mergedBatches.length
              ? BookStatus.ready
              : BookStatus.converting,
        );
        await _db.updateBookMetadataPreservingCheckpoint(currentBook);
        _emit(
          currentBook,
          'Lote ${batch.batchIndex + 1}/${mergedBatches.length} descargado y listo offline.',
          runtimeName: ownedRuntimeName,
        );
      }

      currentBook = currentBook.copyWith(status: BookStatus.ready);
      await _db.updateBookMetadataPreservingCheckpoint(currentBook);
      _emit(currentBook, '¡Audiolibro listo para escuchar offline!');
    } catch (e) {
      currentBook = currentBook.copyWith(
        status: BookStatus.error,
        errorMessage: e.toString(),
      );
      await _db.updateBookMetadataPreservingCheckpoint(currentBook);
      _emit(
        currentBook,
        'Error en conversión',
        runtimeName: ownedRuntimeName,
        error: e.toString(),
      );
      rethrow;
    } finally {
      if (autoDeleteRuntimeWhenDone && ownedRuntimeName != null) {
        try {
          await _runtimeManager.releaseOwnedRuntime(ownedRuntimeName);
        } catch (_) {
          // Leave owned record in SQLite so the UI kill-switch banner surfaces it.
        }
      }
      await _safeDisableWakelock();
      _isRunning = false;
      _activeBookId = null;
      _priorityBatchIndex = null;
    }
  }

  static List<T> _orderFromBatchIndex<T>(List<T> items, int startFrom) {
    if (items.isEmpty || startFrom <= 0 || startFrom >= items.length) {
      return items;
    }
    return [...items.sublist(startFrom), ...items.sublist(0, startFrom)];
  }

  Future<void> _convertBookLocally(
    BookRecord book,
    TtsEngineOption engineOption, {
    int startFromBatchIndex = 0,
  }) async {
    final isPocketClone = engineOption == TtsEngineOption.pocketLocal;
    final isPocketPreset = engineOption == TtsEngineOption.pocketPreset;
    final usesPocket = isPocketClone || isPocketPreset;
    var currentBook = book.copyWith(
      status: BookStatus.preparing,
      clearError: true,
    );
    await _db.updateBookMetadataPreservingCheckpoint(currentBook);
    _emit(
      currentBook,
      isPocketClone
          ? 'Preparando clonación de voz offline (Pocket TTS)...'
          : isPocketPreset
              ? 'Preparando voz expresiva offline (Pocket TTS)...'
              : 'Verificando modelo local Kokoro-82M INT8...',
    );

    try {
      await _safeEnableWakelock();

      KokoroModelPaths? kokoroPaths;
      PocketModelPaths? pocketPaths;
      VoiceProfileRecord? voiceProfile;
      String? referenceWavPath;

      if (isPocketClone) {
        if (currentBook.voice.isNotEmpty) {
          voiceProfile = await _db.getVoiceProfile(currentBook.voice);
        }
        if (voiceProfile == null) {
          final profiles = await _db.listVoiceProfiles();
          if (profiles.isNotEmpty) {
            voiceProfile = profiles.first;
          }
        }
        if (voiceProfile == null || !voiceProfile.hasAnySample) {
          throw StateError(
            'No hay una voz clonada configurada. Graba o importa tu voz en Ajustes → Mi Voz (Clonación Offline).',
          );
        }
      } else if (!isPocketPreset) {
        kokoroPaths = await _kokoroModelManager.ensureModelReady(
          onProgress: (status, _) => _emit(currentBook, status),
        );
      }

      final existingBatches = await _db.listBatchesForBook(currentBook.id);
      final hasPopulatedBatches =
          existingBatches.isNotEmpty &&
          existingBatches.any((b) => !b.isDone && b.fullText.trim().isNotEmpty) &&
          currentBook.tocEntries.isNotEmpty;

      final List<AudioBatchRecord> mergedBatches;
      final List<TocEntry> tocEntries;
      final String detectedLang;

      if (hasPopulatedBatches) {
        // Reuse persisted text batches & TOC (e.g. after voice swap or
        // single-chapter slicing upgrade) so we never needlessly re-parse the PDF.
        mergedBatches = existingBatches;
        tocEntries = currentBook.tocEntries;
        detectedLang =
            (currentBook.language.isNotEmpty && currentBook.language != 'auto')
                ? currentBook.language
                : LocalPdfProcessor.detectLanguageSimple(
                    existingBatches.take(8).map((b) => b.fullText).join(' '),
                  );
      } else {
        _emit(currentBook, 'Extrayendo texto del PDF localmente...');
        final manifest = await LocalPdfProcessor.preparePdfFile(
          File(currentBook.pdfLocalPath),
          languageOverride: currentBook.language,
        );
        detectedLang = manifest.language;
        tocEntries = manifest.tocEntries;
        final existingByIndex = {
          for (final b in existingBatches) b.batchIndex: b,
        };
        mergedBatches = manifest.batches.map((b) {
          final prev = existingByIndex[b.batchIndex];
          if (prev != null &&
              prev.isDone &&
              File(prev.localAudioPath!).existsSync()) {
            return prev;
          }
          return AudioBatchRecord(
            bookId: currentBook.id,
            batchIndex: b.batchIndex,
            chapterIndex: b.chapterIndex,
            chapterTitle: b.chapterTitle,
            previewText: b.chunks.map((c) => c.text).join(' '),
            status: 'pending',
            pageNumber: b.pageNumber,
            slicingVersion: LocalPdfProcessor.slicingVersion,
          );
        }).toList();
        await _db.upsertBatches(mergedBatches);
      }

      late final String resolvedVoice;

      if (isPocketClone) {
        resolvedVoice = voiceProfile!.id;
        final voiceSample = voiceProfile.resolveSampleForLanguage(detectedLang);
        if (voiceSample == null || !File(voiceSample.wavPath).existsSync()) {
          throw StateError(
            'El audio de referencia para "${voiceProfile.name}" no existe. Vuelve a grabar tu voz en Ajustes → Mi Voz.',
          );
        }
        referenceWavPath = voiceSample.wavPath;
        pocketPaths = await _pocketModelManager.ensureModelReady(
          detectedLang,
          variant: PocketModelVariant.resolveForLanguage(
            voiceProfile.modelVariant,
            detectedLang,
          ),
          onProgress: (status, _) => _emit(currentBook, status),
        );
      } else if (isPocketPreset) {
        final normalized = engineOption.normalizeVoiceId(currentBook.voice);
        resolvedVoice = normalized.isNotEmpty
            ? normalized
            : engineOption.defaultVoiceFor(detectedLang);
        referenceWavPath = await _ensureBundledPresetWav(resolvedVoice);
        pocketPaths = await _pocketModelManager.ensureModelReady(
          detectedLang,
          variant: PocketModelVariant.defaultForLanguage(detectedLang),
          onProgress: (status, _) => _emit(currentBook, status),
        );
      } else {
        resolvedVoice = currentBook.voice.isNotEmpty
            ? currentBook.voice
            : engineOption.defaultVoiceFor(detectedLang);
      }

      var completedCount = mergedBatches.where((b) => b.isDone).length;
      currentBook = currentBook.copyWith(
        language: detectedLang,
        voice: resolvedVoice,
        status: BookStatus.converting,
        totalBatches: mergedBatches.length,
        completedBatches: completedCount,
        tocEntries: tocEntries,
      );
      await _db.updateBookMetadataPreservingCheckpoint(currentBook);

      final docsDir = await _docsDirProvider();
      final localVoiceKey = currentBook.voiceCacheKey;
      final localAudioDir = Directory(
        p.join(docsDir.path, 'books', currentBook.id, 'audio', localVoiceKey),
      );
      await localAudioDir.create(recursive: true);

      final doneIndices = <int>{
        for (final b in mergedBatches)
          if (b.isDone) b.batchIndex,
      };
      final queue = _orderFromBatchIndex(
        List<int>.generate(mergedBatches.length, (i) => i),
        startFromBatchIndex,
      ).where((idx) => !doneIndices.contains(idx)).toList();

      while (queue.isNotEmpty) {
        if (_priorityBatchIndex != null) {
          final jumpTo = _priorityBatchIndex!;
          _priorityBatchIndex = null;
          final reordered = _orderFromBatchIndex(
            List<int>.generate(mergedBatches.length, (i) => i),
            jumpTo,
          ).where((idx) => !doneIndices.contains(idx)).toList();
          queue
            ..clear()
            ..addAll(reordered);
          if (queue.isEmpty) break;
        }

        final i = queue.removeAt(0);
        if (doneIndices.contains(i)) continue;
        final targetBatch = mergedBatches[i];

        if (_cancelRequested) {
          currentBook = currentBook.copyWith(status: BookStatus.paused);
          await _db.updateBookMetadataPreservingCheckpoint(currentBook);
          _emit(currentBook, 'Conversión local pausada por el usuario.');
          return;
        }

        _emit(
          currentBook,
          'Sintetizando: ${targetBatch.chapterTitle} (${targetBatch.batchIndex + 1}/${mergedBatches.length})...',
        );

        final fileName =
            'batch_${targetBatch.batchIndex.toString().padLeft(4, '0')}.wav';
        final outWavPath = p.join(localAudioDir.path, fileName);
        final chunkTexts = [
          if (targetBatch.fullText.trim().isNotEmpty)
            targetBatch.fullText.trim()
          else
            targetBatch.chapterTitle,
        ];

        final result = usesPocket
            ? (pocketPaths!.isZipVoice
                  ? await _localZipVoiceService.synthesizeBatch(
                      modelPaths: pocketPaths,
                      chunkTexts: chunkTexts,
                      referenceWavPath: referenceWavPath!,
                      outputWavPath: outWavPath,
                    )
                  : await _localPocketService.synthesizeBatch(
                      modelPaths: pocketPaths,
                      chunkTexts: chunkTexts,
                      referenceWavPath: referenceWavPath!,
                      outputWavPath: outWavPath,
                    ))
            : await _localKokoroService.synthesizeBatch(
                modelPaths: kokoroPaths!,
                chunkTexts: chunkTexts,
                language: detectedLang,
                voice: resolvedVoice,
                outputWavPath: outWavPath,
              );

        final timings = result.chunkTimings
            .map(ChunkTiming.fromJson)
            .toList();

        await _db.markBatchCompleted(
          bookId: currentBook.id,
          batchIndex: targetBatch.batchIndex,
          localAudioPath: result.outputPath,
          durationSec: result.durationSec,
          chunkTimings: timings,
          voiceKey: localVoiceKey,
        );

        doneIndices.add(targetBatch.batchIndex);
        completedCount = doneIndices.length;
        currentBook = currentBook.copyWith(
          completedBatches: completedCount,
          status: completedCount >= mergedBatches.length
              ? BookStatus.ready
              : BookStatus.converting,
        );
        await _db.updateBookMetadataPreservingCheckpoint(currentBook);
        _emit(
          currentBook,
          'Fragmento ${targetBatch.batchIndex + 1}/${mergedBatches.length} listo.',
        );
      }

      currentBook = currentBook.copyWith(status: BookStatus.ready);
      await _db.updateBookMetadataPreservingCheckpoint(currentBook);
      _emit(currentBook, '¡Audiolibro listo para escuchar offline!');
    } catch (e) {
      currentBook = currentBook.copyWith(
        status: BookStatus.error,
        errorMessage: e.toString(),
      );
      await _db.updateBookMetadataPreservingCheckpoint(currentBook);
      _emit(currentBook, 'Error en conversión local', error: e.toString());
      rethrow;
    } finally {
      await _safeDisableWakelock();
      _isRunning = false;
      _activeBookId = null;
      _priorityBatchIndex = null;
    }
  }

  Future<String> _ensureBundledPresetWav(String presetId) async {
    final docsDir = await _docsDirProvider();
    final presetsDir = Directory(p.join(docsDir.path, 'pocket_presets'));
    await presetsDir.create(recursive: true);
    final outFile = File(p.join(presetsDir.path, '$presetId.wav'));
    if (outFile.existsSync() && outFile.lengthSync() > 44) {
      return outFile.path;
    }
    final data = await rootBundle.load('assets/pocket_voices/$presetId.wav');
    await outFile.writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      flush: true,
    );
    return outFile.path;
  }

  Future<void> _runBootstrap({
    required String session,
    required String bookId,
    required TtsEngineOption engineOption,
  }) async {
    final pkgs = ['pymupdf', ...engineOption.pipPackages];
    final needsEspeak = engineOption == TtsEngineOption.kokoro;
    final bootstrapCode = '''
import os, shutil, subprocess, sys
os.makedirs("/content/reader/worker", exist_ok=True)
os.makedirs("/content/reader/jobs/$bookId", exist_ok=True)

apt_pkgs = []
if not shutil.which("ffmpeg"):
    apt_pkgs.append("ffmpeg")
if ${needsEspeak ? 'True' : 'False'} and not shutil.which("espeak-ng"):
    apt_pkgs.append("espeak-ng")
if apt_pkgs:
    subprocess.run(["apt-get", "update", "-qq"], check=True)
    subprocess.run(["apt-get", "install", "-y", "-qq", *apt_pkgs], check=True)

pkgs = ${jsonEncode(pkgs)}
proc = subprocess.run(
    [sys.executable, "-m", "pip", "install", "-q", *pkgs],
    capture_output=True,
    text=True,
)
if proc.returncode != 0:
    raise RuntimeError("pip install failed: " + (proc.stderr or proc.stdout)[-800:])

print("<<<READER_JSON_START>>>")
print('{"ok": true}')
print("<<<READER_JSON_END>>>")
''';
    final res = await _mcp.executeCode(session: session, code: bootstrapCode);
    if (res.hasError) {
      throw ColabMcpException(
        'Error instalando dependencias en Colab: ${res.errorMessage}',
      );
    }
  }

  void _emit(
    BookRecord book,
    String stage, {
    String? runtimeName,
    String? error,
  }) {
    if (!_progressController.isClosed) {
      _progressController.add(
        ConversionProgress(
          bookId: book.id,
          stage: stage,
          completedBatches: book.completedBatches,
          totalBatches: book.totalBatches,
          runtimeName: runtimeName,
          error: error,
        ),
      );
    }
  }

  Future<void> _safeEnableWakelock() async {
    await WakelockCoordinator.acquire('conversion');
  }

  Future<void> _safeDisableWakelock() async {
    await WakelockCoordinator.release('conversion');
  }

  void dispose() {
    _localKokoroService.dispose();
    _localPocketService.dispose();
    _localZipVoiceService.dispose();
    _progressController.close();
  }
}
