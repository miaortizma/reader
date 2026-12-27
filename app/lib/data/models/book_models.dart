import 'dart:convert';

class VoiceOption {
  const VoiceOption(this.id, this.label);
  final String id;
  final String label;
}

enum TtsEngineOption {
  kokoroLocal(
    id: 'kokoro_local',
    label: 'Kokoro-82M Local (Offline)',
    subtitle: '100% offline en tu celular (INT8, sin Colab ni login)',
    defaultVoiceEs: 'ef_dora',
    defaultVoiceEn: 'af_heart',
    pipPackages: [],
    isLocal: true,
    voices: [
      VoiceOption('', 'Automática según idioma'),
      VoiceOption('ef_dora', 'Dora (Español — Femenina)'),
      VoiceOption('em_alex', 'Alex (Español — Masculina)'),
      VoiceOption('af_heart', 'Heart (Inglés US — Femenina)'),
      VoiceOption('af_bella', 'Bella (Inglés US — Femenina)'),
      VoiceOption('af_sarah', 'Sarah (Inglés US — Femenina)'),
      VoiceOption('am_michael', 'Michael (Inglés US — Masculina)'),
      VoiceOption('am_adam', 'Adam (Inglés US — Masculina)'),
      VoiceOption('bf_emma', 'Emma (Inglés UK — Femenina)'),
      VoiceOption('bm_george', 'George (Inglés UK — Masculina)'),
    ],
  ),
  pocketPreset(
    id: 'pocket_preset',
    label: 'Pocket TTS Expresivo (Offline)',
    subtitle: 'Voces de narrador con emoción natural (EN y ES, sin grabar tu voz)',
    defaultVoiceEs: 'alba_casual',
    defaultVoiceEn: 'alba_casual',
    pipPackages: [],
    isLocal: true,
    voices: [
      VoiceOption('alba_casual', 'Alba (Femenina · Expresiva y cálida)'),
      VoiceOption('alba_calm', 'Clara (Femenina · Serena / Narración)'),
      VoiceOption('bill_narrator', 'Mateo / Bill (Masculina · Narrador clásico)'),
      VoiceOption('peter_deep', 'Arturo / Peter (Masculina · Voz profunda)'),
    ],
  ),
  pocketLocal(
    id: 'pocket_local',
    label: 'Mi Voz — Pocket TTS (Offline)',
    subtitle: 'Clona tu voz 100% en tu celular (EN y ES, sin subir audio)',
    defaultVoiceEs: '',
    defaultVoiceEn: '',
    pipPackages: [],
    isLocal: true,
    supportsVoiceCloning: true,
    voices: [],
  ),
  kokoro(
    id: 'kokoro',
    label: 'Kokoro-82M (Colab GPU)',
    subtitle: 'En tu GPU de Google Colab (Apache 2.0)',
    defaultVoiceEs: 'ef_dora',
    defaultVoiceEn: 'af_heart',
    pipPackages: ['kokoro-onnx', 'soundfile'],
    voices: [
      VoiceOption('', 'Automática según idioma'),
      VoiceOption('ef_dora', 'Dora (Español — Femenina)'),
      VoiceOption('em_alex', 'Alex (Español — Masculina)'),
      VoiceOption('af_heart', 'Heart (Inglés US — Femenina)'),
      VoiceOption('af_bella', 'Bella (Inglés US — Femenina)'),
      VoiceOption('af_sarah', 'Sarah (Inglés US — Femenina)'),
      VoiceOption('am_michael', 'Michael (Inglés US — Masculina)'),
      VoiceOption('am_adam', 'Adam (Inglés US — Masculina)'),
      VoiceOption('bf_emma', 'Emma (Inglés UK — Femenina)'),
      VoiceOption('bm_george', 'George (Inglés UK — Masculina)'),
    ],
  ),
  qwen3(
    id: 'qwen3',
    label: 'Qwen3-TTS 0.6B (Colab GPU)',
    subtitle: 'Alta naturalidad en español y multilingüe (Colab GPU)',
    defaultVoiceEs: 'Serena',
    defaultVoiceEn: 'Ryan',
    pipPackages: ['qwen-tts', 'soundfile'],
    voices: [
      VoiceOption('', 'Automática según idioma'),
      VoiceOption('Serena', 'Serena (Femenina)'),
      VoiceOption('Ryan', 'Ryan (Masculina)'),
      VoiceOption('Vivian', 'Vivian (Femenina)'),
      VoiceOption('Aiden', 'Aiden (Masculina)'),
    ],
  ),
  chatterbox(
    id: 'chatterbox',
    label: 'Chatterbox Multilingual (Colab GPU)',
    subtitle: 'Expresivo, 23 idiomas incluyendo español (Colab GPU)',
    defaultVoiceEs: '',
    defaultVoiceEn: '',
    pipPackages: ['chatterbox-tts', 'soundfile'],
    voices: [
      VoiceOption('', 'Voz por defecto (Multilingüe)'),
    ],
  );

  const TtsEngineOption({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.defaultVoiceEs,
    required this.defaultVoiceEn,
    required this.pipPackages,
    required this.voices,
    this.isLocal = false,
    this.supportsVoiceCloning = false,
  });

  final String id;
  final String label;
  final String subtitle;
  final String defaultVoiceEs;
  final String defaultVoiceEn;
  final List<String> pipPackages;
  final List<VoiceOption> voices;
  final bool isLocal;
  final bool supportsVoiceCloning;

  String normalizeVoiceId(String voice) {
    final trimmed = voice.trim();
    if (voices.any((v) => v.id == trimmed)) return trimmed;
    return voices.isNotEmpty ? voices.first.id : '';
  }

  String defaultVoiceFor(String language) =>
      language.toLowerCase().startsWith('en') ? defaultVoiceEn : defaultVoiceEs;

  static TtsEngineOption fromId(String id) {
    return TtsEngineOption.values.firstWhere(
      (e) => e.id == id,
      orElse: () => TtsEngineOption.kokoroLocal,
    );
  }
}

enum BookStatus {
  queued,
  preparing,
  converting,
  ready,
  paused,
  error;

  static BookStatus fromName(String value) {
    return BookStatus.values.firstWhere(
      (s) => s.name == value,
      orElse: () => BookStatus.queued,
    );
  }
}

class TocEntry {
  const TocEntry({
    required this.title,
    required this.level,
    required this.pageNumber,
    required this.startBatchIndex,
    required this.endBatchIndex,
    this.source = 'detected',
  });

  final String title;
  final int level;
  final int pageNumber;
  final int startBatchIndex;
  final int endBatchIndex;
  final String source;

  int get batchCount => endBatchIndex >= startBatchIndex
      ? (endBatchIndex - startBatchIndex + 1)
      : 0;

  Map<String, dynamic> toJson() => {
    'title': title,
    'level': level,
    'page_number': pageNumber,
    'start_batch_index': startBatchIndex,
    'end_batch_index': endBatchIndex,
    'source': source,
  };

  factory TocEntry.fromJson(Map<String, dynamic> json) {
    return TocEntry(
      title: json['title'] as String? ?? 'Sección',
      level: (json['level'] as int?) ?? 0,
      pageNumber: (json['page_number'] as int?) ?? 1,
      startBatchIndex: (json['start_batch_index'] as int?) ?? 0,
      endBatchIndex: (json['end_batch_index'] as int?) ?? 0,
      source: json['source'] as String? ?? 'detected',
    );
  }

  static List<TocEntry> decodeList(String rawJson) {
    if (rawJson.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(TocEntry.fromJson)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static String encodeList(List<TocEntry> entries) {
    if (entries.isEmpty) return '';
    return jsonEncode(entries.map((e) => e.toJson()).toList());
  }
}

class BookRecord {
  const BookRecord({
    required this.id,
    required this.title,
    required this.pdfLocalPath,
    required this.language,
    required this.ttsEngine,
    required this.voice,
    required this.status,
    this.totalBatches = 0,
    this.completedBatches = 0,
    this.lastBatchIndex = 0,
    this.lastPositionMs = 0,
    this.furthestBatchIndex = 0,
    this.furthestPositionMs = 0,
    this.lastReadAt,
    this.errorMessage,
    this.tocEntries = const [],
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final String pdfLocalPath;
  final String language;
  final String ttsEngine;
  final String voice;
  final BookStatus status;
  final int totalBatches;
  final int completedBatches;
  final int lastBatchIndex;
  final int lastPositionMs;
  final int furthestBatchIndex;
  final int furthestPositionMs;
  final DateTime? lastReadAt;
  final String? errorMessage;
  final List<TocEntry> tocEntries;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// Audio synthesis completion ratio (0..1) — shown only in technical stats
  /// or while synthesis is actively running.
  double get progress =>
      totalBatches <= 0 ? 0.0 : (completedBatches / totalBatches).clamp(0.0, 1.0);

  /// Highest batch index the user has read to (respecting manual bookmark
  /// overrides and never regressing when re-reading earlier passages).
  int get effectiveFurthestBatchIndex => furthestBatchIndex;

  /// True reading progress (0..1) based on the user's automatic bookmark.
  double get readingProgress {
    if (totalBatches <= 0) return 0.0;
    final hasStarted =
        furthestBatchIndex > 0 ||
        furthestPositionMs > 0 ||
        lastBatchIndex > 0 ||
        lastPositionMs > 0 ||
        lastReadAt != null;
    if (!hasStarted) return 0.0;
    final idx = furthestBatchIndex > 0 ? furthestBatchIndex : lastBatchIndex;
    return ((idx + 1) / totalBatches).clamp(0.0, 1.0);
  }

  /// Finds the most specific TOC entry title covering [batchIndex].
  String? chapterTitleForBatch(int batchIndex) {
    String? match;
    for (final entry in tocEntries) {
      if (batchIndex >= entry.startBatchIndex &&
          batchIndex <= entry.endBatchIndex) {
        match = entry.title;
      }
    }
    return match;
  }

  bool get hasPlayableAudio => completedBatches > 0;

  /// Stable filesystem-safe cache key identifying an engine + voice combo so
  /// a single book can retain synthesized audio for multiple voices in parallel
  /// (e.g. Chatterbox on Colab + Pocket TTS voices + Kokoro) without overwriting.
  static String buildVoiceCacheKey({
    required String engineId,
    required String voice,
  }) {
    final e = engineId
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    final rawV = voice.trim();
    final v = rawV.isEmpty
        ? 'default'
        : rawV.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]+'), '_');
    return '${e.isEmpty ? 'tts' : e}__$v';
  }

  String get voiceCacheKey =>
      buildVoiceCacheKey(engineId: ttsEngine, voice: voice);

  BookRecord copyWith({
    String? title,
    String? language,
    String? ttsEngine,
    String? voice,
    BookStatus? status,
    int? totalBatches,
    int? completedBatches,
    int? lastBatchIndex,
    int? lastPositionMs,
    int? furthestBatchIndex,
    int? furthestPositionMs,
    DateTime? lastReadAt,
    String? errorMessage,
    bool clearError = false,
    List<TocEntry>? tocEntries,
    DateTime? updatedAt,
  }) {
    return BookRecord(
      id: id,
      title: title ?? this.title,
      pdfLocalPath: pdfLocalPath,
      language: language ?? this.language,
      ttsEngine: ttsEngine ?? this.ttsEngine,
      voice: voice ?? this.voice,
      status: status ?? this.status,
      totalBatches: totalBatches ?? this.totalBatches,
      completedBatches: completedBatches ?? this.completedBatches,
      lastBatchIndex: lastBatchIndex ?? this.lastBatchIndex,
      lastPositionMs: lastPositionMs ?? this.lastPositionMs,
      furthestBatchIndex: furthestBatchIndex ?? this.furthestBatchIndex,
      furthestPositionMs: furthestPositionMs ?? this.furthestPositionMs,
      lastReadAt: lastReadAt ?? this.lastReadAt,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      tocEntries: tocEntries ?? this.tocEntries,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now().toUtc(),
    );
  }

  Map<String, Object?> toMap() => {
    'id': id,
    'title': title,
    'pdf_local_path': pdfLocalPath,
    'language': language,
    'tts_engine': ttsEngine,
    'voice': voice,
    'status': status.name,
    'total_batches': totalBatches,
    'completed_batches': completedBatches,
    'last_batch_index': lastBatchIndex,
    'last_position_ms': lastPositionMs,
    'furthest_batch_index': furthestBatchIndex,
    'furthest_position_ms': furthestPositionMs,
    'last_read_at': lastReadAt?.toUtc().toIso8601String(),
    'error_message': errorMessage,
    'toc_json': TocEntry.encodeList(tocEntries),
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
  };

  factory BookRecord.fromMap(Map<String, Object?> map) {
    final lastBatch = (map['last_batch_index'] as int?) ?? 0;
    final lastPos = (map['last_position_ms'] as int?) ?? 0;
    return BookRecord(
      id: map['id'] as String,
      title: map['title'] as String,
      pdfLocalPath: map['pdf_local_path'] as String,
      language: map['language'] as String? ?? 'auto',
      ttsEngine: map['tts_engine'] as String? ?? 'kokoro_local',
      voice: map['voice'] as String? ?? '',
      status: BookStatus.fromName(map['status'] as String? ?? 'queued'),
      totalBatches: (map['total_batches'] as int?) ?? 0,
      completedBatches: (map['completed_batches'] as int?) ?? 0,
      lastBatchIndex: lastBatch,
      lastPositionMs: lastPos,
      furthestBatchIndex: (map['furthest_batch_index'] as int?) ?? lastBatch,
      furthestPositionMs: (map['furthest_position_ms'] as int?) ?? lastPos,
      lastReadAt: map['last_read_at'] != null
          ? DateTime.tryParse(map['last_read_at'] as String)
          : null,
      errorMessage: map['error_message'] as String?,
      tocEntries: TocEntry.decodeList(map['toc_json'] as String? ?? ''),
      createdAt:
          DateTime.tryParse(map['created_at'] as String? ?? '') ??
          DateTime.now().toUtc(),
      updatedAt:
          DateTime.tryParse(map['updated_at'] as String? ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}

class ChunkTiming {
  const ChunkTiming({
    required this.startSec,
    required this.endSec,
    required this.text,
  });

  final double startSec;
  final double endSec;
  final String text;

  Map<String, dynamic> toJson() => {
    'start_sec': startSec,
    'end_sec': endSec,
    'text': text,
  };

  factory ChunkTiming.fromJson(Map<String, dynamic> json) {
    return ChunkTiming(
      startSec: ((json['start_sec'] as num?) ?? 0).toDouble(),
      endSec: ((json['end_sec'] as num?) ?? 0).toDouble(),
      text: json['text'] as String? ?? '',
    );
  }
}

class AudioBatchRecord {
  const AudioBatchRecord({
    required this.bookId,
    required this.batchIndex,
    required this.chapterIndex,
    required this.chapterTitle,
    this.localAudioPath,
    this.durationSec = 0.0,
    this.status = 'pending',
    this.previewText = '',
    this.chunkTimings = const [],
    this.pageNumber = 0,
    this.slicingVersion = 'v1-legacy',
  });

  final String bookId;
  final int batchIndex;
  final int chapterIndex;
  final String chapterTitle;
  final String? localAudioPath;
  final double durationSec;
  final String status;
  final String previewText;
  final List<ChunkTiming> chunkTimings;
  final int pageNumber;
  final String slicingVersion;

  bool get isDone => status == 'done' && localAudioPath != null;

  String get fullText => chunkTimings.isNotEmpty
      ? chunkTimings.map((c) => c.text).join(' ')
      : previewText;

  AudioBatchRecord copyWith({
    int? batchIndex,
    String? localAudioPath,
    double? durationSec,
    String? status,
    String? previewText,
    List<ChunkTiming>? chunkTimings,
    int? pageNumber,
    String? slicingVersion,
  }) {
    return AudioBatchRecord(
      bookId: bookId,
      batchIndex: batchIndex ?? this.batchIndex,
      chapterIndex: chapterIndex,
      chapterTitle: chapterTitle,
      localAudioPath: localAudioPath ?? this.localAudioPath,
      durationSec: durationSec ?? this.durationSec,
      status: status ?? this.status,
      previewText: previewText ?? this.previewText,
      chunkTimings: chunkTimings ?? this.chunkTimings,
      pageNumber: pageNumber ?? this.pageNumber,
      slicingVersion: slicingVersion ?? this.slicingVersion,
    );
  }

  Map<String, Object?> toMap() => {
    'book_id': bookId,
    'batch_index': batchIndex,
    'chapter_index': chapterIndex,
    'chapter_title': chapterTitle,
    'local_audio_path': localAudioPath,
    'duration_sec': durationSec,
    'status': status,
    'preview_text': previewText,
    'chunk_timings_json': chunkTimings.isEmpty
        ? ''
        : jsonEncode(chunkTimings.map((c) => c.toJson()).toList()),
    'page_number': pageNumber,
    'slicing_version': slicingVersion,
  };

  factory AudioBatchRecord.fromMap(Map<String, Object?> map) {
    final rawTimings = map['chunk_timings_json'] as String? ?? '';
    final timings = <ChunkTiming>[];
    if (rawTimings.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawTimings);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map<String, dynamic>) {
              timings.add(ChunkTiming.fromJson(item));
            }
          }
        }
      } catch (_) {}
    }
    return AudioBatchRecord(
      bookId: map['book_id'] as String,
      batchIndex: (map['batch_index'] as int?) ?? 0,
      chapterIndex: (map['chapter_index'] as int?) ?? 0,
      chapterTitle: map['chapter_title'] as String? ?? 'Capítulo',
      localAudioPath: map['local_audio_path'] as String?,
      durationSec: ((map['duration_sec'] as num?) ?? 0).toDouble(),
      status: map['status'] as String? ?? 'pending',
      previewText: map['preview_text'] as String? ?? '',
      chunkTimings: timings,
      pageNumber: (map['page_number'] as int?) ?? 0,
      slicingVersion: (map['slicing_version'] as String?) ?? 'v1-legacy',
    );
  }
}

enum BookmarkKind {
  autoFurthest('auto_furthest'),
  autoScroll('auto_scroll'),
  manual('manual');

  const BookmarkKind(this.id);
  final String id;

  static BookmarkKind fromId(String? value) {
    return BookmarkKind.values.firstWhere(
      (k) => k.id == value,
      orElse: () => BookmarkKind.manual,
    );
  }
}

/// Unified bookmark model covering both the single automatic reading-progress
/// bookmark (`autoFurthest`) and user-saved bookmarks (`manual`), so every
/// jump-to-position flow shares one code path.
class BookmarkRecord {
  const BookmarkRecord({
    required this.id,
    required this.bookId,
    required this.kind,
    required this.batchIndex,
    this.positionMs = 0,
    this.label = '',
    this.excerpt = '',
    required this.createdAt,
    required this.updatedAt,
  });

  static String autoFurthestId(String bookId) => 'auto_furthest:$bookId';
  static String autoScrollId(String bookId) => 'auto_scroll:$bookId';

  final String id;
  final String bookId;
  final BookmarkKind kind;
  final int batchIndex;
  final int positionMs;
  final String label;
  final String excerpt;
  final DateTime createdAt;
  final DateTime updatedAt;

  bool get isAutoFurthest => kind == BookmarkKind.autoFurthest;
  bool get isAutoScroll => kind == BookmarkKind.autoScroll;

  Map<String, Object?> toMap() => {
    'id': id,
    'book_id': bookId,
    'kind': kind.id,
    'batch_index': batchIndex,
    'position_ms': positionMs,
    'label': label,
    'excerpt': excerpt,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
  };

  factory BookmarkRecord.fromMap(Map<String, Object?> map) {
    final now = DateTime.now().toUtc();
    return BookmarkRecord(
      id: map['id'] as String,
      bookId: map['book_id'] as String,
      kind: BookmarkKind.fromId(map['kind'] as String?),
      batchIndex: (map['batch_index'] as int?) ?? 0,
      positionMs: (map['position_ms'] as int?) ?? 0,
      label: map['label'] as String? ?? '',
      excerpt: map['excerpt'] as String? ?? '',
      createdAt:
          DateTime.tryParse(map['created_at'] as String? ?? '') ?? now,
      updatedAt:
          DateTime.tryParse(map['updated_at'] as String? ?? '') ?? now,
    );
  }
}

/// Centralized, pure reading-progress metrics computed once and shared across
/// Library cards, the Reader's non-fullscreen chapter progress bar, and TOC.
class BookReadingMetrics {
  const BookReadingMetrics({
    required this.totalBatches,
    required this.currentBatchIndex,
    required this.furthestBatchIndex,
    required this.bookProgress,
    this.currentChapter,
    this.chapterProgress,
  });

  final int totalBatches;
  final int currentBatchIndex;
  final int furthestBatchIndex;
  final double bookProgress;
  final TocEntry? currentChapter;
  final double? chapterProgress;

  int get bookProgressPercent => (bookProgress * 100).round();
  int? get chapterProgressPercent =>
      chapterProgress == null ? null : (chapterProgress! * 100).round();

  bool get isBehindFurthest => furthestBatchIndex > currentBatchIndex + 2;

  static BookReadingMetrics compute({
    required BookRecord book,
    int? activeBatchIndex,
    int? totalBatchesOverride,
    List<TocEntry>? tocEntriesOverride,
    BookmarkRecord? autoFurthestBookmark,
  }) {
    final total = totalBatchesOverride ?? book.totalBatches;
    final toc = tocEntriesOverride ?? book.tocEntries;
    final currentIdx = activeBatchIndex ?? book.lastBatchIndex;
    final furthestIdx =
        autoFurthestBookmark?.batchIndex ?? book.furthestBatchIndex;

    final hasStarted =
        furthestIdx > 0 ||
        book.furthestPositionMs > 0 ||
        currentIdx > 0 ||
        book.lastPositionMs > 0 ||
        book.lastReadAt != null;

    final double bookProg;
    if (total <= 0 || !hasStarted) {
      bookProg = 0.0;
    } else {
      final refIdx = furthestIdx > 0 ? furthestIdx : currentIdx;
      bookProg = ((refIdx + 1) / total).clamp(0.0, 1.0);
    }

    // Match the most specific (deepest/last) TOC entry covering currentIdx.
    TocEntry? chapter;
    if (toc.isNotEmpty) {
      for (final entry in toc) {
        if (currentIdx >= entry.startBatchIndex &&
            currentIdx <= entry.endBatchIndex) {
          chapter = entry;
        }
      }
    }

    double? chapterProg;
    if (chapter != null && chapter.batchCount > 0 && hasStarted) {
      final within = (currentIdx - chapter.startBatchIndex + 1).clamp(
        0,
        chapter.batchCount,
      );
      chapterProg = (within / chapter.batchCount).clamp(0.0, 1.0);
    }

    return BookReadingMetrics(
      totalBatches: total,
      currentBatchIndex: currentIdx,
      furthestBatchIndex: furthestIdx,
      bookProgress: bookProg,
      currentChapter: chapter,
      chapterProgress: chapterProg,
    );
  }
}

/// A single local WAV recording for a [VoiceProfileRecord] in a specific
/// language (`'es'`, `'en'`, etc.) so bilingual users get natural accents.
class VoiceSampleRecord {
  const VoiceSampleRecord({
    required this.id,
    required this.profileId,
    required this.language,
    required this.wavPath,
    required this.durationSec,
    required this.createdAt,
  });

  final String id;
  final String profileId;
  final String language; // 'es' | 'en'
  final String wavPath;
  final double durationSec;
  final DateTime createdAt;

  Map<String, Object?> toMap() => {
    'id': id,
    'profile_id': profileId,
    'language': language,
    'wav_path': wavPath,
    'duration_sec': durationSec,
    'created_at': createdAt.toUtc().toIso8601String(),
  };

  factory VoiceSampleRecord.fromMap(Map<String, Object?> map) {
    return VoiceSampleRecord(
      id: map['id'] as String,
      profileId: map['profile_id'] as String,
      language: map['language'] as String? ?? 'es',
      wavPath: map['wav_path'] as String,
      durationSec: ((map['duration_sec'] as num?) ?? 0).toDouble(),
      createdAt:
          DateTime.tryParse(map['created_at'] as String? ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}

/// Private on-device voice profile with 1 or more per-language WAV samples
/// and its own selectable Pocket TTS checkpoint (`modelVariant`).
class VoiceProfileRecord {
  VoiceProfileRecord({
    required this.id,
    required this.name,
    this.defaultLanguage = 'es',
    this.modelVariant = 'sherpa_fp32_en',
    this.samples = const [],
    required this.createdAt,
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? createdAt;

  final String id;
  final String name;
  final String defaultLanguage;
  final String modelVariant;
  final List<VoiceSampleRecord> samples;
  final DateTime createdAt;
  final DateTime updatedAt;

  bool get hasAnySample => samples.isNotEmpty;

  /// Canonical single language (`'es'` or `'en'`) for this voice profile.
  /// For legacy profiles created before 1-language binding, if the profile has
  /// a single sample recorded in the other language, honor that sample's language.
  String get effectiveLanguage {
    final base = defaultLanguage.toLowerCase().startsWith('en') ? 'en' : 'es';
    if (samples.length == 1) {
      return samples.first.language.toLowerCase().startsWith('en')
          ? 'en'
          : 'es';
    }
    return base;
  }

  /// The single primary sample for this profile's [effectiveLanguage].
  VoiceSampleRecord? get primarySample =>
      sampleForLanguage(effectiveLanguage) ??
      (samples.isNotEmpty ? samples.first : null);

  /// Returns the exact sample for [language] (`'es'` or `'en'`), or `null` if
  /// not yet recorded for that language.
  VoiceSampleRecord? sampleForLanguage(String language) {
    final norm = language.toLowerCase().startsWith('en') ? 'en' : 'es';
    for (final s in samples) {
      if (s.language.toLowerCase() == norm) return s;
    }
    return null;
  }

  /// Resolves the best WAV sample for [language]: exact match first, then
  /// [defaultLanguage], then the first available sample as cross-lingual fallback.
  VoiceSampleRecord? resolveSampleForLanguage(String language) {
    if (samples.isEmpty) return null;
    final norm = language.toLowerCase().startsWith('en') ? 'en' : 'es';
    for (final s in samples) {
      if (s.language.toLowerCase() == norm) return s;
    }
    for (final s in samples) {
      if (s.language.toLowerCase() == defaultLanguage.toLowerCase()) return s;
    }
    return samples.first;
  }

  VoiceProfileRecord copyWith({
    String? name,
    String? defaultLanguage,
    String? modelVariant,
    List<VoiceSampleRecord>? samples,
    DateTime? updatedAt,
  }) {
    return VoiceProfileRecord(
      id: id,
      name: name ?? this.name,
      defaultLanguage: defaultLanguage ?? this.defaultLanguage,
      modelVariant: modelVariant ?? this.modelVariant,
      samples: samples ?? this.samples,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now().toUtc(),
    );
  }

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'default_language': defaultLanguage,
    'model_variant': modelVariant,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
  };

  factory VoiceProfileRecord.fromMap(
    Map<String, Object?> map, {
    List<VoiceSampleRecord> samples = const [],
  }) {
    final now = DateTime.now().toUtc();
    return VoiceProfileRecord(
      id: map['id'] as String,
      name: map['name'] as String? ?? 'Mi voz',
      defaultLanguage: map['default_language'] as String? ?? 'es',
      modelVariant: map['model_variant'] as String? ?? 'sherpa_fp32_en',
      samples: samples,
      createdAt: DateTime.tryParse(map['created_at'] as String? ?? '') ?? now,
      updatedAt: DateTime.tryParse(map['updated_at'] as String? ?? '') ?? now,
    );
  }
}
