/// Cohesive literary illustration styles tailored for 512×512 on-device
/// bookplates that blend naturally into Light, Sepia, Dark, and AMOLED themes.
enum IllustrationStyle {
  woodcutEtching(
    id: 'woodcut_etching',
    label: 'Grabado en tinta',
    subtitle: 'Estilo libro clásico ilustrado (ideal para Sepia y Claro).',
    promptPrefix:
        'classic vintage bookplate illustration, fine ink etching and woodcut engraving, atmospheric crosshatching, warm parchment tones, detailed literary art, ',
    negativePrompt:
        'photorealistic, 3d render, watermark, text, letters, signature, blurry, deformed hands, modern ui, border frame',
  ),
  watercolorWash(
    id: 'watercolor_wash',
    label: 'Acuarela literaria',
    subtitle: 'Pinceladas suaves y luminosas con atmósfera pictórica.',
    promptPrefix:
        'delicate literary watercolor book illustration, soft washes, painterly brushwork, gentle atmospheric light, fine storybook art, ',
    negativePrompt:
        'photorealistic, harsh neon, text, letters, watermark, signature, blurry, deformed, modern photo',
  ),
  charcoalSketch(
    id: 'charcoal_sketch',
    label: 'Carboncillo',
    subtitle: 'Dibujo expresivo en grafito y sombras profundas (ideal para Oscuro).',
    promptPrefix:
        'expressive charcoal and graphite book illustration, dramatic chiaroscuro lighting, fine textured paper sketch, moody literary art, ',
    negativePrompt:
        'color photo, cartoon, text, letters, watermark, signature, blurry, deformed',
  );

  const IllustrationStyle({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.promptPrefix,
    required this.negativePrompt,
  });

  final String id;
  final String label;
  final String subtitle;
  final String promptPrefix;
  final String negativePrompt;

  static IllustrationStyle fromId(String? id) {
    return IllustrationStyle.values.firstWhere(
      (s) => s.id == id,
      orElse: () => IllustrationStyle.woodcutEtching,
    );
  }
}

/// Verified commercial-safe on-device diffusion models compatible with
/// `stable-diffusion.cpp` (MIT). Every entry MUST declare its pre-trained
/// `weightsLicense` (enforced by `architecture_guardrails_test.dart`).
enum IllustrationModelVariant {
  tinySdOpenRail(
    id: 'tiny_sd_openrail',
    label: 'Tiny-SD Bookplate Q4 (512px · 739 MB)',
    subtitle:
        'Modelo compacto destilado de SD 1.5 (CreativeML OpenRAIL-M, uso comercial permitido).',
    weightsLicense: 'CreativeML-OpenRAIL-M',
    fileName: 'segmind_tiny-sd-q4_K.gguf',
    downloadUrl:
        'https://huggingface.co/turingevo/tiny-sd-gguf/resolve/main/segmind_tiny-sd-q4_K.gguf',
    defaultSteps: 10,
    resolution: 512,
  ),
  sd15LcmOpenRail(
    id: 'sd15_q4_openrail',
    label: 'SD 1.5 Pruned Q4 (512px · 1.49 GB)',
    subtitle:
        'Stable Diffusion 1.5 completo cuantizado Q4_0 (CreativeML OpenRAIL-M).',
    weightsLicense: 'CreativeML-OpenRAIL-M',
    fileName: 'stable-diffusion-v1-5-pruned-emaonly-Q4_0.gguf',
    downloadUrl:
        'https://huggingface.co/second-state/stable-diffusion-v1-5-GGUF/resolve/main/stable-diffusion-v1-5-pruned-emaonly-Q4_0.gguf',
    defaultSteps: 12,
    resolution: 512,
  );

  const IllustrationModelVariant({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.weightsLicense,
    required this.fileName,
    required this.downloadUrl,
    required this.defaultSteps,
    required this.resolution,
  });

  final String id;
  final String label;
  final String subtitle;

  /// Explicit license of the pre-trained model weights (NOT just the code).
  final String weightsLicense;
  final String fileName;
  final String downloadUrl;
  final int defaultSteps;
  final int resolution;

  static IllustrationModelVariant fromId(String? id) {
    return IllustrationModelVariant.values.firstWhere(
      (v) => v.id == id,
      orElse: () => IllustrationModelVariant.tinySdOpenRail,
    );
  }
}

/// Lifecycle state of a planned chapter illustration slot.
enum IllustrationStatus {
  /// Chosen by the chapter-start planner, hidden until reader passes `batchIndex`.
  planned('planned'),

  /// Reader has passed `batchIndex` and on-device diffusion is rendering JIT.
  generating('generating'),

  /// Rendered PNG/WebP saved locally and ready to display inline.
  done('done'),

  /// Explicitly dismissed/hidden by the reader.
  hidden('hidden'),

  /// On-device renderer unavailable or failed; stays silent unless retried.
  error('error');

  const IllustrationStatus(this.id);
  final String id;

  static IllustrationStatus fromId(String? id) {
    return IllustrationStatus.values.firstWhere(
      (s) => s.id == id,
      orElse: () => IllustrationStatus.planned,
    );
  }
}

/// Persisted inline bookplate record attached to a specific batch in a chapter.
class BookIllustrationRecord {
  BookIllustrationRecord({
    required this.bookId,
    required this.chapterIndex,
    required this.batchIndex,
    required this.visualScore,
    required this.scenePrompt,
    required this.caption,
    required this.styleId,
    this.status = IllustrationStatus.planned,
    this.localImagePath,
    this.errorMessage,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) : createdAt = createdAt ?? DateTime.now().toUtc(),
       updatedAt = updatedAt ?? DateTime.now().toUtc();

  final String bookId;
  final int chapterIndex;
  final int batchIndex;
  final double visualScore;
  final String scenePrompt;
  final String caption;
  final String styleId;
  final IllustrationStatus status;
  final String? localImagePath;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime updatedAt;

  bool get isReadyToShow =>
      status == IllustrationStatus.done &&
      localImagePath != null &&
      localImagePath!.isNotEmpty;

  BookIllustrationRecord copyWith({
    IllustrationStatus? status,
    String? localImagePath,
    String? styleId,
    String? scenePrompt,
    String? errorMessage,
    bool clearError = false,
    DateTime? updatedAt,
  }) {
    return BookIllustrationRecord(
      bookId: bookId,
      chapterIndex: chapterIndex,
      batchIndex: batchIndex,
      visualScore: visualScore,
      scenePrompt: scenePrompt ?? this.scenePrompt,
      caption: caption,
      styleId: styleId ?? this.styleId,
      status: status ?? this.status,
      localImagePath: localImagePath ?? this.localImagePath,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now().toUtc(),
    );
  }

  Map<String, Object?> toMap() => {
    'book_id': bookId,
    'chapter_index': chapterIndex,
    'batch_index': batchIndex,
    'visual_score': visualScore,
    'scene_prompt': scenePrompt,
    'caption': caption,
    'style_id': styleId,
    'status': status.id,
    'local_image_path': localImagePath,
    'error_message': errorMessage,
    'created_at': createdAt.toUtc().toIso8601String(),
    'updated_at': updatedAt.toUtc().toIso8601String(),
  };

  factory BookIllustrationRecord.fromMap(Map<String, Object?> map) {
    return BookIllustrationRecord(
      bookId: map['book_id'] as String,
      chapterIndex: map['chapter_index'] as int,
      batchIndex: map['batch_index'] as int,
      visualScore: ((map['visual_score'] as num?) ?? 0).toDouble(),
      scenePrompt: map['scene_prompt'] as String? ?? '',
      caption: map['caption'] as String? ?? '',
      styleId: map['style_id'] as String? ?? IllustrationStyle.woodcutEtching.id,
      status: IllustrationStatus.fromId(map['status'] as String?),
      localImagePath: map['local_image_path'] as String?,
      errorMessage: map['error_message'] as String?,
      createdAt:
          DateTime.tryParse(map['created_at'] as String? ?? '') ??
          DateTime.now().toUtc(),
      updatedAt:
          DateTime.tryParse(map['updated_at'] as String? ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}
