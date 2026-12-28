import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'core/auth/colab_auth_service.dart';
import 'core/colab/colab_models.dart';
import 'core/colab/mcp_client.dart';
import 'core/colab/runtime_manager.dart';
import 'core/illustrations/illustration_model_manager.dart';
import 'core/illustrations/illustration_models.dart';
import 'core/local_tts/kokoro_model_manager.dart';
import 'core/local_tts/local_pdf_processor.dart';
import 'core/local_tts/native_voice_recorder.dart';
import 'core/local_tts/pocket_model_manager.dart';
import 'core/local_tts/wav_utils.dart';
import 'core/pdf/native_pdf_page_renderer.dart';
import 'core/pdf/pdf_word_layout.dart';
import 'data/db/reader_database.dart';
import 'data/models/book_models.dart';
import 'services/audio_player_service.dart';
import 'services/conversion_service.dart';
import 'services/illustration_service.dart';

enum AppThemeOption {
  system('system', 'Sistema'),
  light('light', 'Claro'),
  sepia('sepia', 'Sepia'),
  dark('dark', 'Oscuro'),
  amoled('amoled', 'AMOLED');

  const AppThemeOption(this.id, this.label);
  final String id;
  final String label;

  static AppThemeOption fromId(String? id) {
    return AppThemeOption.values.firstWhere(
      (e) => e.id == id,
      orElse: () => AppThemeOption.system,
    );
  }
}

class ReaderAppState extends ChangeNotifier {
  ReaderAppState({
    ReaderDatabase? db,
    ColabAuthService? authService,
    ColabMcpClient? mcpClient,
    ColabRuntimeManager? runtimeManager,
    KokoroModelManager? kokoroModelManager,
    PocketModelManager? pocketModelManager,
    VoiceRecorder? voiceRecorder,
    ConversionService? conversionService,
    AudioPlayerService? playerService,
    IllustrationModelManager? illustrationModelManager,
    IllustrationService? illustrationService,
    PdfPageRenderer? pdfPageRenderer,
    PdfWordLayoutExtractor? pdfWordLayoutExtractor,
  }) {
    this.db = db ?? ReaderDatabase();
    this.authService = authService ?? ColabAuthService();
    this.mcpClient =
        mcpClient ?? ColabMcpClient(authProvider: this.authService);
    this.runtimeManager =
        runtimeManager ??
        ColabRuntimeManager(
          mcpClient: this.mcpClient,
          ownedStore: this.db,
        );
    this.kokoroModelManager = kokoroModelManager ?? KokoroModelManager();
    this.pocketModelManager = pocketModelManager ?? PocketModelManager();
    this.voiceRecorder = voiceRecorder ?? NativeVoiceRecorder();
    this.conversionService =
        conversionService ??
        ConversionService(
          db: this.db,
          mcpClient: this.mcpClient,
          runtimeManager: this.runtimeManager,
          kokoroModelManager: this.kokoroModelManager,
          pocketModelManager: this.pocketModelManager,
        );
    this.playerService =
        playerService ?? AudioPlayerService(db: this.db);
    this.illustrationModelManager =
        illustrationModelManager ?? IllustrationModelManager();
    this.illustrationService =
        illustrationService ??
        IllustrationService(
          db: this.db,
          modelManager: this.illustrationModelManager,
        );
    this.pdfPageRenderer = pdfPageRenderer ?? NativePdfPageRenderer();
    this.pdfWordLayoutExtractor =
        pdfWordLayoutExtractor ?? SyncfusionPdfWordLayoutExtractor();

    _progressSub = this.conversionService.progressStream.listen((progress) {
      activeProgress = progress;
      refreshBooks();
      notifyListeners();
    });
  }

  late final ReaderDatabase db;
  late final ColabAuthService authService;
  late final ColabMcpClient mcpClient;
  late final ColabRuntimeManager runtimeManager;
  late final KokoroModelManager kokoroModelManager;
  late final PocketModelManager pocketModelManager;
  late final VoiceRecorder voiceRecorder;
  late final ConversionService conversionService;
  late final AudioPlayerService playerService;
  late final IllustrationModelManager illustrationModelManager;
  late final IllustrationService illustrationService;
  late final PdfPageRenderer pdfPageRenderer;
  late final PdfWordLayoutExtractor pdfWordLayoutExtractor;

  StreamSubscription<ConversionProgress>? _progressSub;

  List<BookRecord> books = const [];
  ColabCredentials? credentials;
  ColabAuthConfig authConfig = ColabAuthService.compileTimeDefaults;
  List<ColabRuntime> activeOwnedRuntimes = const [];
  ConversionProgress? activeProgress;
  bool isLoading = true;
  bool isSigningIn = false;
  bool autoShutdownGpu = true;
  bool showResourceMonitor = false;
  AppThemeOption appTheme = AppThemeOption.system;
  double readerFontSize = 20.0;
  bool readerUseSerif = true;
  bool keepScreenOnWhileReading = true;
  bool illustrationsEnabled = true;
  IllustrationStyle illustrationStyle = IllustrationStyle.woodcutEtching;
  bool illustrationModelReady = false;
  bool isDownloadingIllustrationModel = false;
  String? illustrationModelStatus;
  double? illustrationModelProgress;
  bool localKokoroReady = false;
  bool isDownloadingLocalModel = false;
  String? localModelStatus;
  double? localModelProgress;

  List<VoiceProfileRecord> voiceProfiles = const [];
  PocketModelVariant pocketModelVariant = PocketModelVariant.sherpaFp32En;
  Map<String, bool> pocketModelReady = {
    'sherpa_fp32_en': false,
    'sherpa_int8_en': false,
    'haex_es': false,
    'haex_en': false,
  };
  String? downloadingPocketKey;
  String? pocketModelStatus;
  double? pocketModelProgress;

  Future<void> initialize() async {
    isLoading = true;
    notifyListeners();
    try {
      authConfig = await authService.loadConfig();
      credentials = await authService.loadCredentials();
      localKokoroReady = await kokoroModelManager.isModelReady();
      illustrationModelReady = await illustrationModelManager.isModelReady();
      final prefs = await db.getAllPrefs();
      pocketModelVariant = PocketModelVariant.fromId(
        prefs['pocket_model_variant'],
      );
      pocketModelReady = await _probePocketModels();
      voiceProfiles = await db.listVoiceProfiles();
      appTheme = AppThemeOption.fromId(prefs['app_theme']);
      final savedFont = double.tryParse(prefs['reader_font_size'] ?? '');
      if (savedFont != null) {
        readerFontSize = savedFont.clamp(16.0, 28.0);
      }
      if (prefs.containsKey('reader_use_serif')) {
        readerUseSerif = prefs['reader_use_serif'] == 'true';
      }
      if (prefs.containsKey('show_resource_monitor')) {
        showResourceMonitor = prefs['show_resource_monitor'] == 'true';
      }
      if (prefs.containsKey('keep_screen_on_reading')) {
        keepScreenOnWhileReading = prefs['keep_screen_on_reading'] == 'true';
      }
      if (prefs.containsKey('illustrations_enabled')) {
        illustrationsEnabled = prefs['illustrations_enabled'] == 'true';
      }
      if (prefs.containsKey('illustration_style')) {
        illustrationStyle = IllustrationStyle.fromId(
          prefs['illustration_style'],
        );
      }
      books = await db.listBooks();
      if (credentials != null) {
        await refreshActiveOwnedRuntimes();
      }
    } catch (_) {
      // Non-fatal on startup (e.g. offline mode).
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  Future<void> refreshLocalModelStatus() async {
    localKokoroReady = await kokoroModelManager.isModelReady();
    _safeNotify();
  }

  void setShowResourceMonitor(bool value) {
    if (showResourceMonitor == value) return;
    showResourceMonitor = value;
    _safeNotify();
    unawaited(_persistPref('show_resource_monitor', value.toString()));
  }

  void setIllustrationsEnabled(bool value) {
    if (illustrationsEnabled == value) return;
    illustrationsEnabled = value;
    _safeNotify();
    unawaited(_persistPref('illustrations_enabled', value.toString()));
  }

  void setIllustrationStyle(IllustrationStyle style) {
    if (illustrationStyle == style) return;
    illustrationStyle = style;
    _safeNotify();
    unawaited(_persistPref('illustration_style', style.id));
  }

  Future<void> downloadIllustrationModel([
    IllustrationModelVariant variant = IllustrationModelVariant.tinySdOpenRail,
  ]) async {
    if (isDownloadingIllustrationModel) return;
    isDownloadingIllustrationModel = true;
    illustrationModelStatus = 'Iniciando descarga ${variant.label}...';
    illustrationModelProgress = 0.0;
    _safeNotify();
    try {
      await illustrationModelManager.ensureModelReady(
        variant: variant,
        onProgress: (status, progress) {
          illustrationModelStatus = status;
          illustrationModelProgress = progress;
          _safeNotify();
        },
      );
      illustrationModelReady = true;
    } finally {
      isDownloadingIllustrationModel = false;
      _safeNotify();
    }
  }

  Future<void> deleteIllustrationModel([
    IllustrationModelVariant variant = IllustrationModelVariant.tinySdOpenRail,
  ]) async {
    await illustrationModelManager.deleteModel(variant);
    illustrationModelReady = false;
    illustrationModelStatus = null;
    illustrationModelProgress = null;
    _safeNotify();
  }

  void setAppTheme(AppThemeOption theme) {
    if (appTheme == theme) return;
    appTheme = theme;
    _safeNotify();
    unawaited(_persistPref('app_theme', theme.id));
  }

  void setReaderFontSize(double size) {
    final clamped = size.clamp(16.0, 28.0);
    if ((readerFontSize - clamped).abs() < 0.01) return;
    readerFontSize = clamped;
    _safeNotify();
    unawaited(_persistPref('reader_font_size', clamped.toStringAsFixed(1)));
  }

  void setReaderUseSerif(bool useSerif) {
    if (readerUseSerif == useSerif) return;
    readerUseSerif = useSerif;
    _safeNotify();
    unawaited(_persistPref('reader_use_serif', useSerif.toString()));
  }

  void setKeepScreenOnWhileReading(bool keepOn) {
    if (keepScreenOnWhileReading == keepOn) return;
    keepScreenOnWhileReading = keepOn;
    _safeNotify();
    unawaited(_persistPref('keep_screen_on_reading', keepOn.toString()));
  }

  Future<void> _persistPref(String key, String value) async {
    try {
      await db.setPref(key, value);
    } catch (_) {
      // Non-fatal in headless test stubs without a backing DB.
    }
  }

  Future<void> downloadLocalKokoroModel() async {
    if (isDownloadingLocalModel) return;
    isDownloadingLocalModel = true;
    localModelStatus = 'Iniciando descarga...';
    localModelProgress = 0.0;
    notifyListeners();
    try {
      await kokoroModelManager.ensureModelReady(
        onProgress: (status, progress) {
          localModelStatus = status;
          localModelProgress = progress;
          notifyListeners();
        },
      );
      localKokoroReady = true;
    } finally {
      isDownloadingLocalModel = false;
      notifyListeners();
    }
  }

  Future<void> deleteLocalKokoroModel() async {
    await kokoroModelManager.deleteModel();
    localKokoroReady = false;
    localModelStatus = null;
    localModelProgress = null;
    notifyListeners();
  }

  Future<void> refreshVoiceProfiles() async {
    if (_disposed) return;
    voiceProfiles = await db.listVoiceProfiles();
    _safeNotify();
  }

  Future<Map<String, bool>> _probePocketModels() async {
    return {
      'sherpa_fp32_en': await pocketModelManager.isModelReady(
        'en',
        variant: PocketModelVariant.sherpaFp32En,
      ),
      'sherpa_int8_en': await pocketModelManager.isModelReady(
        'en',
        variant: PocketModelVariant.sherpaInt8En,
      ),
      'kevin_fp32_es': await pocketModelManager.isModelReady(
        'es',
        variant: PocketModelVariant.kevinFp32Es,
      ),
      'haex_es': await pocketModelManager.isModelReady(
        'es',
        variant: PocketModelVariant.haexInt8Multi,
      ),
      'haex_en': await pocketModelManager.isModelReady(
        'en',
        variant: PocketModelVariant.haexInt8Multi,
      ),
    };
  }

  Future<void> refreshPocketModelStatus() async {
    if (_disposed) return;
    pocketModelReady = await _probePocketModels();
    _safeNotify();
  }

  void setPocketModelVariant(PocketModelVariant variant) {
    if (pocketModelVariant == variant) return;
    pocketModelVariant = variant;
    _safeNotify();
    unawaited(_persistPref('pocket_model_variant', variant.id));
  }

  Future<void> updateVoiceProfileModel(
    VoiceProfileRecord profile,
    PocketModelVariant variant,
  ) async {
    if (profile.modelVariant == variant.id) return;
    final updated = profile.copyWith(modelVariant: variant.id);
    await db.upsertVoiceProfile(updated);
    await refreshVoiceProfiles();
  }

  Future<VoiceProfileRecord> createVoiceProfile(
    String name, {
    String defaultLanguage = 'es',
    PocketModelVariant? modelVariant,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('El nombre del perfil de voz no puede estar vacío.');
    }
    final lang = PocketModelManager.normalizeLanguage(defaultLanguage);
    final variant =
        modelVariant ?? PocketModelVariant.defaultForLanguage(lang);
    final profile = VoiceProfileRecord(
      id: const Uuid().v4(),
      name: trimmed,
      defaultLanguage: lang,
      modelVariant: variant.id,
      createdAt: DateTime.now().toUtc(),
    );
    await db.upsertVoiceProfile(profile);
    await refreshVoiceProfiles();
    return profile;
  }

  Future<String> buildTempRecordingPath(
    String profileId,
    String language,
  ) async {
    final docsDir = await getApplicationDocumentsDirectory();
    final voicesDir = Directory(p.join(docsDir.path, 'voices'));
    await voicesDir.create(recursive: true);
    final lang = PocketModelManager.normalizeLanguage(language);
    return p.join(
      voicesDir.path,
      'tmp_${profileId}_${lang}_${DateTime.now().millisecondsSinceEpoch}.wav',
    );
  }

  Future<VoiceSampleRecord> saveVoiceSample({
    required String profileId,
    required String language,
    required String sourceWavPath,
  }) async {
    final lang = PocketModelManager.normalizeLanguage(language);
    final sourceFile = File(sourceWavPath);
    final prepared = await WavUtils.readAndPrepareFile(sourceWavPath);
    if (prepared.durationSec < 1.5) {
      throw const FormatException(
        'La muestra de voz es demasiado corta. Graba o importa al menos 3 segundos de voz clara.',
      );
    }

    final docsDir = await getApplicationDocumentsDirectory();
    final voicesDir = Directory(p.join(docsDir.path, 'voices'));
    await voicesDir.create(recursive: true);

    final destPath = p.join(voicesDir.path, '${profileId}_$lang.wav');
    final encoded = WavUtils.encodePcm16Wav(
      prepared.samples,
      prepared.sampleRate,
    );
    await File(destPath).writeAsBytes(encoded, flush: true);

    if (p.basename(sourceWavPath).startsWith('tmp_') &&
        sourceWavPath != destPath) {
      try {
        await sourceFile.delete();
      } catch (_) {}
    }

    final sample = VoiceSampleRecord(
      id: '${profileId}_$lang',
      profileId: profileId,
      language: lang,
      wavPath: destPath,
      durationSec: prepared.durationSec,
      createdAt: DateTime.now().toUtc(),
    );
    await db.upsertVoiceSample(sample);
    await refreshVoiceProfiles();
    return sample;
  }

  Future<void> deleteVoiceSample(VoiceSampleRecord sample) async {
    await db.deleteVoiceSample(sample.id);
    try {
      final f = File(sample.wavPath);
      if (await f.exists()) await f.delete();
    } catch (_) {}
    await refreshVoiceProfiles();
  }

  Future<void> deleteVoiceProfile(VoiceProfileRecord profile) async {
    for (final sample in profile.samples) {
      try {
        final f = File(sample.wavPath);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await db.deleteVoiceProfile(profile.id);
    await refreshVoiceProfiles();
  }

  Future<void> downloadPocketModel({
    required PocketModelVariant variant,
    String language = 'en',
  }) async {
    final lang = PocketModelManager.normalizeLanguage(language);
    final key = variant == PocketModelVariant.haexInt8Multi
        ? 'haex_$lang'
        : variant.id;
    if (downloadingPocketKey != null) return;
    downloadingPocketKey = key;
    pocketModelStatus = 'Iniciando descarga ${variant.label}...';
    pocketModelProgress = 0.0;
    _safeNotify();
    try {
      await pocketModelManager.ensureModelReady(
        lang,
        variant: variant,
        onProgress: (status, progress) {
          pocketModelStatus = status;
          pocketModelProgress = progress;
          _safeNotify();
        },
      );
      pocketModelReady = {...pocketModelReady, key: true};
    } finally {
      downloadingPocketKey = null;
      _safeNotify();
    }
  }

  Future<void> deletePocketModel({
    required PocketModelVariant variant,
    String language = 'en',
  }) async {
    final lang = PocketModelManager.normalizeLanguage(language);
    final key = variant == PocketModelVariant.haexInt8Multi
        ? 'haex_$lang'
        : variant.id;
    await pocketModelManager.deleteModel(lang, variant: variant);
    pocketModelReady = {...pocketModelReady, key: false};
    pocketModelStatus = null;
    pocketModelProgress = null;
    _safeNotify();
  }

  bool _disposed = false;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> refreshBooks() async {
    if (_disposed) return;
    books = await db.listBooks();
    _safeNotify();
  }

  /// Manually moves a book's automatic furthest reading bookmark forward or
  /// backward and refreshes Library + Player state.
  Future<void> setFurthestBookmark(
    String bookId, {
    required int batchIndex,
    int positionMs = 0,
    String label = '',
    String excerpt = '',
  }) async {
    await db.setFurthestBookmark(
      bookId,
      batchIndex: batchIndex,
      positionMs: positionMs,
      label: label,
      excerpt: excerpt,
    );
    await refreshBooks();
  }

  Future<List<BookmarkRecord>> listBookmarksForBook(String bookId) {
    return db.listBookmarksForBook(bookId);
  }

  /// Updates the automatic "last manual scroll" bookmark for [bookId].
  Future<void> setAutoScrollBookmark(
    String bookId, {
    required int batchIndex,
    String label = '',
    String excerpt = '',
  }) async {
    await db.setAutoScrollBookmark(
      bookId,
      batchIndex: batchIndex,
      label: label,
      excerpt: excerpt,
    );
  }

  /// Adds a manual bookmark at [batchIndex] (or removes it if one already
  /// exists at the exact same batchIndex, returning `true` when added).
  Future<bool> toggleManualBookmark({
    required String bookId,
    required int batchIndex,
    int positionMs = 0,
    String label = '',
    String excerpt = '',
  }) async {
    final existing = await db.listBookmarksForBook(bookId);
    final match = existing.where(
      (b) => b.kind == BookmarkKind.manual && b.batchIndex == batchIndex,
    );
    if (match.isNotEmpty) {
      for (final b in match) {
        await db.deleteBookmark(b.id);
      }
      _safeNotify();
      return false;
    }
    final now = DateTime.now().toUtc();
    await db.upsertBookmark(
      BookmarkRecord(
        id: const Uuid().v4(),
        bookId: bookId,
        kind: BookmarkKind.manual,
        batchIndex: batchIndex,
        positionMs: positionMs,
        label: label,
        excerpt: excerpt,
        createdAt: now,
        updatedAt: now,
      ),
    );
    _safeNotify();
    return true;
  }

  Future<void> deleteBookmark(String bookmarkId) async {
    await db.deleteBookmark(bookmarkId);
    _safeNotify();
  }

  Future<void> refreshAuth() async {
    authConfig = await authService.loadConfig();
    credentials = await authService.loadCredentials();
    notifyListeners();
  }

  Future<ColabCredentials> signInWithGoogle() async {
    if (isSigningIn) {
      throw StateError('Inicio de sesión ya en progreso.');
    }
    isSigningIn = true;
    notifyListeners();
    try {
      final creds = await authService.signInWithGoogle();
      await refreshAuth();
      await refreshActiveOwnedRuntimes();
      return creds;
    } finally {
      isSigningIn = false;
      notifyListeners();
    }
  }

  Future<void> refreshActiveOwnedRuntimes() async {
    try {
      activeOwnedRuntimes = await runtimeManager.findActiveOwnedRuntimes();
    } catch (_) {
      // Ignore if offline or token expired; Settings displays auth errors explicitly.
    }
    notifyListeners();
  }

  Future<int> shutdownAllOwnedRuntimes() async {
    final deleted = await runtimeManager.releaseAllOwnedRuntimes();
    activeOwnedRuntimes = const [];
    notifyListeners();
    return deleted;
  }

  Future<BookRecord> importPdfBook({
    required File sourcePdf,
    required String title,
    required String language,
    required TtsEngineOption engine,
    String voice = '',
  }) async {
    final bookId = const Uuid().v4();
    final docsDir = await getApplicationDocumentsDirectory();
    final bookDir = Directory(p.join(docsDir.path, 'books', bookId));
    await bookDir.create(recursive: true);

    final copiedPdf = await sourcePdf.copy(p.join(bookDir.path, 'source.pdf'));
    final now = DateTime.now().toUtc();
    final record = BookRecord(
      id: bookId,
      title: title.trim().isEmpty
          ? p.basenameWithoutExtension(sourcePdf.path)
          : title.trim(),
      pdfLocalPath: copiedPdf.path,
      language: language,
      ttsEngine: engine.id,
      voice: voice.trim(),
      status: BookStatus.queued,
      createdAt: now,
      updatedAt: now,
    );

    await db.upsertBook(record);
    await refreshBooks();
    return record;
  }

  Future<void> startConversion(
    BookRecord book, {
    int startFromBatchIndex = 0,
  }) async {
    try {
      await conversionService.convertBook(
        book,
        autoDeleteRuntimeWhenDone: autoShutdownGpu,
        startFromBatchIndex: startFromBatchIndex,
      );
    } finally {
      await refreshBooks();
      await refreshActiveOwnedRuntimes();
    }
  }

  /// Pre-extracts the PDF interactive Table of Contents and batches locally
  /// so the user can browse chapters and jump/generate any section immediately.
  Future<({List<AudioBatchRecord> batches, List<TocEntry> tocEntries})>
      ensureBookOutline(BookRecord book) async {
    final latestBook = await db.getBook(book.id) ?? book;
    final existing = await db.listBatchesForBook(book.id);
    final hasAnyAudio = existing.any((b) => b.isDone);
    final needsPageBackfill =
        existing.length > 3 &&
        existing.every((b) => b.pageNumber <= 1) &&
        File(latestBook.pdfLocalPath).existsSync();
    if (existing.isNotEmpty &&
        latestBook.tocEntries.isNotEmpty &&
        !needsPageBackfill) {
      return (batches: existing, tocEntries: latestBook.tocEntries);
    }

    final manifest = await LocalPdfProcessor.preparePdfFile(
      File(latestBook.pdfLocalPath),
      languageOverride: latestBook.language,
    );

    List<AudioBatchRecord> finalBatches = existing;
    if (!hasAnyAudio) {
      await db.deleteBatchesForBook(latestBook.id);
      finalBatches = manifest.batches
          .map(
            (b) => AudioBatchRecord(
              bookId: latestBook.id,
              batchIndex: b.batchIndex,
              chapterIndex: b.chapterIndex,
              chapterTitle: b.chapterTitle,
              previewText: b.chunks.map((c) => c.text).join(' '),
              status: 'pending',
              pageNumber: b.pageNumber,
              slicingVersion: LocalPdfProcessor.slicingVersion,
            ),
          )
          .toList();
      await db.upsertBatches(finalBatches);
    } else if (needsPageBackfill && manifest.batches.isNotEmpty) {
      final pageByIdx = {
        for (final b in manifest.batches) b.batchIndex: b.pageNumber,
      };
      finalBatches = existing
          .map(
            (b) => b.copyWith(
              pageNumber: pageByIdx[b.batchIndex] ?? b.pageNumber,
            ),
          )
          .toList();
      await db.upsertBatches(finalBatches);
    }

    await db.updateBookMetadataPreservingCheckpoint(
      latestBook.copyWith(
        language: manifest.language,
        totalBatches: finalBatches.length,
        tocEntries: manifest.tocEntries,
      ),
    );
    await refreshBooks();
    return (batches: finalBatches, tocEntries: manifest.tocEntries);
  }

  /// Surgically re-slices ONLY [chapterIndex] using the latest
  /// [LocalPdfProcessor.slicingVersion], preserving all other chapters' audio
  /// files, timings, and `done` status untouched.
  Future<AudioBatchRecord?> reprocessChapterWithLatestSlicing(
    BookRecord book,
    int chapterIndex,
  ) async {
    // Prevent race condition: stop any active conversion for this book before
    // deleting/splicing batches in SQLite so old batches can never overwrite
    // the freshly sliced chapter.
    if (conversionService.isRunning &&
        conversionService.activeBookId == book.id) {
      conversionService.requestCancel();
      for (var i = 0; i < 60 && conversionService.isRunning; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    final latestBook = await db.getBook(book.id) ?? book;
    final existingBatches = await db.listBatchesForBook(latestBook.id);
    if (existingBatches.isEmpty) return null;

    LocalPdfProcessor.clearCacheForPath(latestBook.pdfLocalPath);
    final manifest = await LocalPdfProcessor.preparePdfFile(
      File(latestBook.pdfLocalPath),
      languageOverride: latestBook.language,
    );

    final replacement = manifest.batches
        .where((b) => b.chapterIndex == chapterIndex)
        .toList();
    if (replacement.isEmpty) return null;

    final spliced = LocalPdfProcessor.spliceChapterBatches(
      bookId: latestBook.id,
      existingBatches: existingBatches,
      existingToc: latestBook.tocEntries.isNotEmpty
          ? latestBook.tocEntries
          : manifest.tocEntries,
      chapterIndex: chapterIndex,
      replacementChapterBatches: replacement,
    );

    for (final stalePath in spliced.staleAudioPaths) {
      try {
        final f = File(stalePath);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }

    await db.deleteBatchesForBook(latestBook.id);
    await db.upsertBatches(spliced.batches);

    final completedCount = spliced.batches.where((b) => b.isDone).length;
    await db.updateBookMetadataPreservingCheckpoint(
      latestBook.copyWith(
        totalBatches: spliced.batches.length,
        completedBatches: completedCount,
        tocEntries: spliced.tocEntries,
        status: completedCount >= spliced.batches.length
            ? BookStatus.ready
            : BookStatus.paused,
      ),
    );

    if (playerService.currentBookId == latestBook.id) {
      try {
        await playerService.appendNewBatches(spliced.batches);
      } catch (_) {}
    }
    await refreshBooks();

    if (spliced.chapterStartBatchIndex >= 0 &&
        spliced.chapterStartBatchIndex < spliced.batches.length) {
      return spliced.batches[spliced.chapterStartBatchIndex];
    }
    return null;
  }

  /// Re-slices ALL chapters in [book] that are on an older `slicingVersion`
  /// into [LocalPdfProcessor.slicingVersion] in a single pass while preserving
  /// chapters already on the latest version and remapping the user's current
  /// reading position (chapter + page) so they never lose their place.
  Future<({int updatedChapters, int totalBatches, AudioBatchRecord? resumeBatch})>
      reprocessBookWithLatestSlicing(
        BookRecord book, {
        int? anchorChapterIndex,
        int? anchorPageNumber,
      }) async {
    if (conversionService.isRunning &&
        conversionService.activeBookId == book.id) {
      conversionService.requestCancel();
      for (var i = 0; i < 60 && conversionService.isRunning; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    final latestBook = await db.getBook(book.id) ?? book;
    final existingBatches = await db.listBatchesForBook(latestBook.id);

    // Remember where the user was reading so we can remap their position cleanly.
    AudioBatchRecord? currentBatch;
    for (final b in existingBatches) {
      if (b.batchIndex == latestBook.lastBatchIndex) {
        currentBatch = b;
        break;
      }
    }
    final targetChapterIdx =
        anchorChapterIndex ?? currentBatch?.chapterIndex ?? 0;
    final targetPageNum =
        anchorPageNumber ?? currentBatch?.pageNumber ?? 1;

    LocalPdfProcessor.clearCacheForPath(latestBook.pdfLocalPath);
    final manifest = await LocalPdfProcessor.preparePdfFile(
      File(latestBook.pdfLocalPath),
      languageOverride: latestBook.language,
    );

    // Identify which chapters already have up-to-date audio we can keep.
    final legacyChapters = <int>{};
    for (final b in existingBatches) {
      if (b.slicingVersion != LocalPdfProcessor.slicingVersion) {
        legacyChapters.add(b.chapterIndex);
      }
    }

    final stalePaths = <String>[];
    final List<AudioBatchRecord> finalBatches;
    final List<TocEntry> finalToc;
    final int updatedChaptersCount;

    if (existingBatches.isEmpty ||
        legacyChapters.length >= manifest.tocEntries.length) {
      // Full clean rebuild of all batches with latest slicingVersion.
      for (final b in existingBatches) {
        if (b.localAudioPath != null && b.localAudioPath!.isNotEmpty) {
          stalePaths.add(b.localAudioPath!);
        }
      }
      finalBatches = manifest.batches
          .map(
            (b) => AudioBatchRecord(
              bookId: latestBook.id,
              batchIndex: b.batchIndex,
              chapterIndex: b.chapterIndex,
              chapterTitle: b.chapterTitle,
              previewText: b.previewText,
              status: 'pending',
              pageNumber: b.pageNumber,
              slicingVersion: LocalPdfProcessor.slicingVersion,
            ),
          )
          .toList();
      finalToc = manifest.tocEntries;
      updatedChaptersCount = manifest.tocEntries.length;
    } else {
      // Surgically splice only the outdated chapters, keeping already-updated ones intact.
      var workingBatches = existingBatches;
      var workingToc = latestBook.tocEntries.isNotEmpty
          ? latestBook.tocEntries
          : manifest.tocEntries;
      final sortedLegacy = legacyChapters.toList()..sort();
      var count = 0;
      for (final chIdx in sortedLegacy) {
        final replacement = manifest.batches
            .where((b) => b.chapterIndex == chIdx)
            .toList();
        if (replacement.isEmpty) continue;
        final res = LocalPdfProcessor.spliceChapterBatches(
          bookId: latestBook.id,
          existingBatches: workingBatches,
          existingToc: workingToc,
          chapterIndex: chIdx,
          replacementChapterBatches: replacement,
        );
        stalePaths.addAll(res.staleAudioPaths);
        workingBatches = res.batches;
        workingToc = res.tocEntries;
        count++;
      }
      finalBatches = workingBatches;
      finalToc = workingToc;
      updatedChaptersCount = count;
    }

    for (final path in stalePaths) {
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }

    await db.deleteBatchesForBook(latestBook.id);
    await db.upsertBatches(finalBatches);

    // Remap the user's reading position onto the closest batch in the same chapter/page.
    AudioBatchRecord? resumeBatch;
    if (finalBatches.isNotEmpty) {
      resumeBatch = finalBatches.firstWhere(
        (b) =>
            b.chapterIndex == targetChapterIdx &&
            b.pageNumber >= targetPageNum,
        orElse: () => finalBatches.firstWhere(
          (b) => b.chapterIndex == targetChapterIdx,
          orElse: () => finalBatches.first,
        ),
      );
    }

    final completedCount = finalBatches.where((b) => b.isDone).length;
    final remappedIdx = resumeBatch?.batchIndex ?? 0;
    await db.upsertBook(
      latestBook.copyWith(
        language: manifest.language,
        totalBatches: finalBatches.length,
        completedBatches: completedCount,
        lastBatchIndex: remappedIdx,
        lastPositionMs: 0,
        furthestBatchIndex: remappedIdx,
        furthestPositionMs: 0,
        tocEntries: finalToc,
        status: completedCount >= finalBatches.length && finalBatches.isNotEmpty
            ? BookStatus.ready
            : BookStatus.paused,
        clearError: true,
      ),
    );
    await db.setFurthestBookmark(
      latestBook.id,
      batchIndex: remappedIdx,
      positionMs: 0,
      label: resumeBatch?.chapterTitle ?? '',
      excerpt: resumeBatch?.fullText ?? '',
    );

    if (playerService.currentBookId == latestBook.id) {
      if (completedCount == 0) {
        await playerService.clearIfBook(latestBook.id);
      } else {
        try {
          await playerService.appendNewBatches(finalBatches);
        } catch (_) {}
      }
    }
    await refreshBooks();

    return (
      updatedChapters: updatedChaptersCount,
      totalBatches: finalBatches.length,
      resumeBatch: resumeBatch,
    );
  }

  void cancelActiveConversion() {
    conversionService.requestCancel();
    notifyListeners();
  }

  Future<BookRecord> updateBookSettings(
    BookRecord book, {
    required String language,
    required TtsEngineOption engine,
    required String voice,
    bool resetAudio = true,
  }) async {
    final trimmedVoice = voice.trim();
    final changed =
        book.language != language ||
        book.ttsEngine != engine.id ||
        book.voice != trimmedVoice;

    var updated = book.copyWith(
      language: language,
      ttsEngine: engine.id,
      voice: trimmedVoice,
      clearError: true,
    );

    if (resetAudio && changed) {
      await playerService.clearIfBook(book.id);
      // Preserve previously synthesized audio under the old voiceKey and
      // immediately restore any cached batches for the new voiceKey so users
      // can freely compare Chatterbox (Colab), Pocket TTS, and Kokoro without
      // losing already-generated audio!
      final restoredCount = await db.switchBookVoiceAudioCache(
        bookId: book.id,
        oldVoiceKey: book.voiceCacheKey,
        newVoiceKey: updated.voiceCacheKey,
      );
      updated = updated.copyWith(
        status: (updated.totalBatches > 0 && restoredCount >= updated.totalBatches)
            ? BookStatus.ready
            : BookStatus.paused,
        completedBatches: restoredCount,
        lastPositionMs: 0,
      );
    }

    await db.upsertBook(updated);
    await refreshBooks();
    return updated;
  }

  Future<void> deleteBook(BookRecord book) async {
    await playerService.clearIfBook(book.id);
    LocalPdfProcessor.clearCacheForPath(book.pdfLocalPath);
    await db.deleteBook(book.id);
    try {
      final bookDir = File(book.pdfLocalPath).parent;
      if (await bookDir.exists()) {
        await bookDir.delete(recursive: true);
      }
    } catch (_) {}
    await refreshBooks();
  }

  @override
  void dispose() {
    _disposed = true;
    _progressSub?.cancel();
    conversionService.dispose();
    playerService.dispose();
    illustrationService.dispose();
    super.dispose();
  }
}
