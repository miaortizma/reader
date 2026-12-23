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
  });

  final String id;
  final String label;
  final String subtitle;
  final String defaultVoiceEs;
  final String defaultVoiceEn;
  final List<String> pipPackages;
  final List<VoiceOption> voices;
  final bool isLocal;

  String normalizeVoiceId(String voice) {
    final trimmed = voice.trim();
    return voices.any((v) => v.id == trimmed) ? trimmed : '';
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

  bool get isDone => status == 'done' && localAudioPath != null;

  String get fullText => chunkTimings.isNotEmpty
      ? chunkTimings.map((c) => c.text).join(' ')
      : previewText;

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
    );
  }
}
