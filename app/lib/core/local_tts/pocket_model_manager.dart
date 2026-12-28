import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'zipvoice_lexicon_builder.dart';

/// Selectable on-device voice-cloning checkpoints compatible with
/// `sherpa_onnx 2.0.4`'s `OfflineTtsPocketModelConfig`. Users can swap between
/// models at any time while reusing their existing recorded voice samples.
enum PocketModelVariant {
  sherpaFp32En(
    id: 'sherpa_fp32_en',
    label: 'Pocket TTS Oficial FP32 (EN · 160 MB)',
    subtitle: 'Máxima fidelidad sin cuantización INT8 (inglés oficial sherpa-onnx).',
    isOfficialTarBz2: true,
    supportsSpanish: false,
    archiveName: 'sherpa-onnx-pocket-tts-2026-01-26',
    archiveUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/sherpa-onnx-pocket-tts-2026-01-26.tar.bz2',
    usesInt8Weights: false,
  ),
  sherpaInt8En(
    id: 'sherpa_int8_en',
    label: 'Pocket TTS Oficial INT8 (EN · 94 MB)',
    subtitle: 'Versión compacta oficial de sherpa-onnx (inglés).',
    isOfficialTarBz2: true,
    supportsSpanish: false,
    archiveName: 'sherpa-onnx-pocket-tts-int8-2026-01-26',
    archiveUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/sherpa-onnx-pocket-tts-int8-2026-01-26.tar.bz2',
    usesInt8Weights: true,
  ),
  zipvoiceDistillInt8En(
    id: 'zipvoice_distill_int8_en',
    label: 'ZipVoice Distill INT8 (EN · 155 MB)',
    subtitle:
        'Clonación zero-shot rápida por flow-matching (k2-fsa · inglés).',
    isOfficialTarBz2: true,
    supportsSpanish: false,
    archiveName: 'sherpa-onnx-zipvoice-distill-int8-zh-en-emilia',
    archiveUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/sherpa-onnx-zipvoice-distill-int8-zh-en-emilia.tar.bz2',
    usesInt8Weights: true,
    isZipVoice: true,
  ),
  kevinFp32Es(
    id: 'kevin_fp32_es',
    label: 'Pocket TTS FP32 (ES · 420 MB)',
    subtitle: 'Máxima fidelidad sin cuantización INT8 para español (FP32 completo).',
    isOfficialTarBz2: false,
    supportsSpanish: true,
    archiveName: 'kevin_fp32_es',
    archiveUrl: '',
    usesInt8Weights: false,
  ),
  haexInt8Multi(
    id: 'haex_int8_multi',
    label: 'Pocket TTS Multilingüe INT8 (ES + EN)',
    subtitle: 'Modelo comunitario con soporte nativo para español e inglés.',
    isOfficialTarBz2: false,
    supportsSpanish: true,
    archiveName: 'haex_int8_multi',
    archiveUrl: '',
    usesInt8Weights: true,
  );

  const PocketModelVariant({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.isOfficialTarBz2,
    required this.supportsSpanish,
    required this.archiveName,
    required this.archiveUrl,
    required this.usesInt8Weights,
    this.isZipVoice = false,
  });

  final String id;
  final String label;
  final String subtitle;
  final bool isOfficialTarBz2;
  final bool supportsSpanish;
  final String archiveName;
  final String archiveUrl;
  final bool usesInt8Weights;
  final bool isZipVoice;

  static PocketModelVariant fromId(String? id) {
    return PocketModelVariant.values.firstWhere(
      (v) => v.id == id,
      orElse: () => PocketModelVariant.sherpaFp32En,
    );
  }

  /// Returns only the checkpoints that natively support [language] (`'es'` or `'en'`).
  static List<PocketModelVariant> variantsForLanguage(String language) {
    final isEn = language.toLowerCase().startsWith('en');
    if (isEn) {
      return const [
        PocketModelVariant.sherpaFp32En,
        PocketModelVariant.sherpaInt8En,
        PocketModelVariant.zipvoiceDistillInt8En,
        PocketModelVariant.haexInt8Multi,
      ];
    }
    return const [
      PocketModelVariant.kevinFp32Es,
      PocketModelVariant.haexInt8Multi,
    ];
  }

  /// Best default FP32 checkpoint for [language] (`'es'` or `'en'`).
  static PocketModelVariant defaultForLanguage(String language) {
    final isEn = language.toLowerCase().startsWith('en');
    return isEn
        ? PocketModelVariant.sherpaFp32En
        : PocketModelVariant.kevinFp32Es;
  }

  /// Ensures [variant] is compatible with [language], falling back to the
  /// language's default FP32 checkpoint if mismatched.
  static PocketModelVariant resolveForLanguage(
    String? id,
    String language,
  ) {
    final allowed = variantsForLanguage(language);
    final parsed = PocketModelVariant.values.where((v) => v.id == id);
    if (parsed.isNotEmpty && allowed.contains(parsed.first)) {
      return parsed.first;
    }
    return defaultForLanguage(language);
  }
}

class PocketModelPaths {
  const PocketModelPaths({
    required this.variant,
    required this.language,
    required this.rootDir,
    required this.lmMainPath,
    required this.lmFlowPath,
    required this.encoderPath,
    required this.decoderPath,
    required this.textConditionerPath,
    required this.vocabJsonPath,
    required this.tokenScoresJsonPath,
    this.vocoderPath,
    this.tokensPath,
    this.lexiconPath,
  });

  final PocketModelVariant variant;
  final String language;
  final String rootDir;
  final String lmMainPath;
  final String lmFlowPath;
  final String encoderPath;
  final String decoderPath;
  final String textConditionerPath;
  final String vocabJsonPath;
  final String tokenScoresJsonPath;
  final String? vocoderPath;
  final String? tokensPath;
  final String? lexiconPath;

  bool get isZipVoice => variant.isZipVoice;

  bool get exists {
    if (isZipVoice) {
      return File(encoderPath).existsSync() &&
          File(decoderPath).existsSync() &&
          vocoderPath != null &&
          File(vocoderPath!).existsSync() &&
          tokensPath != null &&
          File(tokensPath!).existsSync() &&
          lexiconPath != null &&
          File(lexiconPath!).existsSync();
    }
    return File(lmMainPath).existsSync() &&
        File(lmFlowPath).existsSync() &&
        File(encoderPath).existsSync() &&
        File(decoderPath).existsSync() &&
        File(textConditionerPath).existsSync() &&
        File(vocabJsonPath).existsSync() &&
        File(tokenScoresJsonPath).existsSync();
  }
}

/// Manages on-demand download & local storage of selectable Pocket TTS
/// voice-cloning checkpoints (official `k2-fsa/sherpa-onnx` FP32/INT8 English
/// bundles AND `haex-space/pocket-tts-sherpa-onnx` multilingual ES/EN packs).
class PocketModelManager {
  PocketModelManager({http.Client? httpClient})
    : _http = httpClient ?? http.Client();

  static const supportedLanguages = ['es', 'en'];

  static const _hfBaseUrl =
      'https://huggingface.co/haex-space/pocket-tts-sherpa-onnx/resolve/main';

  static const _zipVoiceVocoderUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/vocoder-models/vocos_24khz.onnx';
  static const _enMisakiLexiconUrl =
      'https://huggingface.co/csukuangfj/kokoro-multi-lang-v1_0/resolve/main/lexicon-us-en.txt';

  static const _kevinEsBaseUrl =
      'https://huggingface.co/KevinAHM/pocket-tts-onnx/resolve/main/onnx/spanish';

  static const Map<String, String> _kevinFp32EsFileUrls = {
    'lm_main.onnx': '$_kevinEsBaseUrl/flow_lm_main.onnx',
    'lm_flow.onnx': '$_kevinEsBaseUrl/flow_lm_flow.onnx',
    'decoder.onnx': '$_kevinEsBaseUrl/mimi_decoder.onnx',
    'text_conditioner.onnx': '$_kevinEsBaseUrl/text_conditioner.onnx',
    'encoder.onnx': '$_hfBaseUrl/es/encoder.onnx',
    'vocab.json': '$_hfBaseUrl/es/vocab.json',
    'token_scores.json': '$_hfBaseUrl/es/token_scores.json',
  };

  static const _haexRequiredFiles = [
    'lm_main.int8.onnx',
    'lm_flow.int8.onnx',
    'encoder.onnx',
    'decoder.int8.onnx',
    'text_conditioner.onnx',
    'vocab.json',
    'token_scores.json',
  ];

  final http.Client _http;

  static String normalizeLanguage(String language) =>
      language.toLowerCase().startsWith('en') ? 'en' : 'es';

  /// Resolves the effective variant for [language]: if the book is Spanish and
  /// the selected variant is EN-only, automatically uses `haexInt8Multi` for ES.
  static PocketModelVariant effectiveVariantFor(
    String language,
    PocketModelVariant selected,
  ) {
    final lang = normalizeLanguage(language);
    if (lang == 'es' && !selected.supportsSpanish) {
      return PocketModelVariant.haexInt8Multi;
    }
    if (lang == 'en' && selected == PocketModelVariant.kevinFp32Es) {
      return PocketModelVariant.sherpaFp32En;
    }
    return selected;
  }

  Future<Directory> _modelsRoot() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory(p.join(docs.path, 'models', 'pocket_tts'));
  }

  Future<PocketModelPaths> resolvePaths(
    String language, {
    PocketModelVariant variant = PocketModelVariant.sherpaFp32En,
  }) async {
    final lang = normalizeLanguage(language);
    final eff = effectiveVariantFor(lang, variant);
    final root = await _modelsRoot();

    if (eff.isZipVoice) {
      final dir = p.join(root.path, eff.archiveName);
      return PocketModelPaths(
        variant: eff,
        language: 'en',
        rootDir: dir,
        lmMainPath: '',
        lmFlowPath: '',
        encoderPath: p.join(dir, 'encoder.int8.onnx'),
        decoderPath: p.join(dir, 'decoder.int8.onnx'),
        textConditionerPath: '',
        vocabJsonPath: '',
        tokenScoresJsonPath: '',
        vocoderPath: p.join(dir, 'vocos_24khz.onnx'),
        tokensPath: p.join(dir, 'tokens.txt'),
        lexiconPath: p.join(dir, 'lexicon_en.txt'),
      );
    }

    if (eff.isOfficialTarBz2) {
      final dir = p.join(root.path, eff.archiveName);
      final lmMain = eff.usesInt8Weights ? 'lm_main.int8.onnx' : 'lm_main.onnx';
      final lmFlow = eff.usesInt8Weights ? 'lm_flow.int8.onnx' : 'lm_flow.onnx';
      final decoder = eff.usesInt8Weights
          ? 'decoder.int8.onnx'
          : 'decoder.onnx';
      return PocketModelPaths(
        variant: eff,
        language: 'en',
        rootDir: dir,
        lmMainPath: p.join(dir, lmMain),
        lmFlowPath: p.join(dir, lmFlow),
        encoderPath: p.join(dir, 'encoder.onnx'),
        decoderPath: p.join(dir, decoder),
        textConditionerPath: p.join(dir, 'text_conditioner.onnx'),
        vocabJsonPath: p.join(dir, 'vocab.json'),
        tokenScoresJsonPath: p.join(dir, 'token_scores.json'),
      );
    }

    if (eff == PocketModelVariant.kevinFp32Es) {
      final dir = p.join(root.path, eff.archiveName);
      return PocketModelPaths(
        variant: eff,
        language: 'es',
        rootDir: dir,
        lmMainPath: p.join(dir, 'lm_main.onnx'),
        lmFlowPath: p.join(dir, 'lm_flow.onnx'),
        encoderPath: p.join(dir, 'encoder.onnx'),
        decoderPath: p.join(dir, 'decoder.onnx'),
        textConditionerPath: p.join(dir, 'text_conditioner.onnx'),
        vocabJsonPath: p.join(dir, 'vocab.json'),
        tokenScoresJsonPath: p.join(dir, 'token_scores.json'),
      );
    }

    // Legacy / multilingual haex-space path (compatible with existing downloads).
    final dir = p.join(root.path, lang);
    return PocketModelPaths(
      variant: eff,
      language: lang,
      rootDir: dir,
      lmMainPath: p.join(dir, 'lm_main.int8.onnx'),
      lmFlowPath: p.join(dir, 'lm_flow.int8.onnx'),
      encoderPath: p.join(dir, 'encoder.onnx'),
      decoderPath: p.join(dir, 'decoder.int8.onnx'),
      textConditionerPath: p.join(dir, 'text_conditioner.onnx'),
      vocabJsonPath: p.join(dir, 'vocab.json'),
      tokenScoresJsonPath: p.join(dir, 'token_scores.json'),
    );
  }

  Future<bool> isModelReady(
    String language, {
    PocketModelVariant variant = PocketModelVariant.sherpaFp32En,
  }) async {
    final paths = await resolvePaths(language, variant: variant);
    return paths.exists;
  }

  Future<PocketModelPaths> ensureModelReady(
    String language, {
    PocketModelVariant variant = PocketModelVariant.sherpaFp32En,
    void Function(String status, double? progress)? onProgress,
  }) async {
    final lang = normalizeLanguage(language);
    final eff = effectiveVariantFor(lang, variant);
    final paths = await resolvePaths(lang, variant: eff);
    if (paths.exists) return paths;

    if (eff.isZipVoice) {
      return _downloadZipVoiceBundle(eff, paths, onProgress: onProgress);
    }
    if (eff.isOfficialTarBz2) {
      return _downloadOfficialTarBz2(eff, paths, onProgress: onProgress);
    }
    if (eff == PocketModelVariant.kevinFp32Es) {
      return _downloadNamedFiles(
        title: 'Pocket FP32 (ES)',
        fileUrls: _kevinFp32EsFileUrls,
        paths: paths,
        onProgress: onProgress,
      );
    }
    return _downloadHaexFiles(lang, paths, onProgress: onProgress);
  }

  Future<PocketModelPaths> _downloadOfficialTarBz2(
    PocketModelVariant variant,
    PocketModelPaths paths, {
    void Function(String status, double? progress)? onProgress,
  }) async {
    final root = await _modelsRoot();
    await root.create(recursive: true);

    final tmpArchive = File(p.join(root.path, '${variant.archiveName}.tar.bz2.part'));
    if (await tmpArchive.exists()) {
      await tmpArchive.delete();
    }

    onProgress?.call('Descargando ${variant.label}...', 0.0);
    final uri = Uri.parse(variant.archiveUrl);
    final streamed = await _http
        .send(http.Request('GET', uri))
        .timeout(const Duration(minutes: 10));
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      await streamed.stream.drain<void>();
      throw HttpException(
        'Error descargando ${variant.label} (HTTP ${streamed.statusCode})',
        uri: uri,
      );
    }

    final totalBytes = streamed.contentLength ?? 0;
    var receivedBytes = 0;
    final sink = tmpArchive.openWrite();
    try {
      await for (final chunk in streamed.stream) {
        sink.add(chunk);
        receivedBytes += chunk.length;
        if (totalBytes > 0) {
          final frac = (receivedBytes / totalBytes).clamp(0.0, 1.0);
          final mbDone = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
          final mbTotal = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
          onProgress?.call(
            'Descargando ${variant.label} ($mbDone / $mbTotal MB)...',
            frac * 0.85,
          );
        }
      }
    } finally {
      await sink.close();
    }

    onProgress?.call('Descomprimiendo ${variant.label}...', 0.9);
    await Isolate.run(() => _extractTarBz2Sync(tmpArchive.path, root.path));

    if (await tmpArchive.exists()) {
      await tmpArchive.delete();
    }

    if (!paths.exists) {
      throw StateError(
        'El paquete ${variant.archiveName} no contiene los archivos ONNX esperados.',
      );
    }

    onProgress?.call('${variant.label} listo offline.', 1.0);
    return paths;
  }

  Future<PocketModelPaths> _downloadZipVoiceBundle(
    PocketModelVariant variant,
    PocketModelPaths paths, {
    void Function(String status, double? progress)? onProgress,
  }) async {
    final root = await _modelsRoot();
    await root.create(recursive: true);

    // 1. Download & extract encoder/decoder/tokens tar.bz2 (~104 MB).
    if (!File(paths.encoderPath).existsSync() ||
        !File(paths.decoderPath).existsSync() ||
        !File(paths.tokensPath!).existsSync()) {
      final tmpArchive = File(
        p.join(root.path, '${variant.archiveName}.tar.bz2.part'),
      );
      if (await tmpArchive.exists()) {
        await tmpArchive.delete();
      }

      onProgress?.call('Descargando ${variant.label} (1/3 modelo)...', 0.0);
      final uri = Uri.parse(variant.archiveUrl);
      final streamed = await _http
          .send(http.Request('GET', uri))
          .timeout(const Duration(minutes: 10));
      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        await streamed.stream.drain<void>();
        throw HttpException(
          'Error descargando ${variant.label} (HTTP ${streamed.statusCode})',
          uri: uri,
        );
      }

      final totalBytes = streamed.contentLength ?? 0;
      var receivedBytes = 0;
      final sink = tmpArchive.openWrite();
      try {
        await for (final chunk in streamed.stream) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          if (totalBytes > 0) {
            final frac = (receivedBytes / totalBytes).clamp(0.0, 1.0);
            final mbDone = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
            final mbTotal = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
            onProgress?.call(
              'Descargando ZipVoice ($mbDone / $mbTotal MB)...',
              frac * 0.55,
            );
          }
        }
      } finally {
        await sink.close();
      }

      onProgress?.call('Descomprimiendo ZipVoice...', 0.6);
      await Isolate.run(() => _extractTarBz2Sync(tmpArchive.path, root.path));
      if (await tmpArchive.exists()) {
        await tmpArchive.delete();
      }
    }

    // 2. Download Vocos 24kHz vocoder (~51.6 MB).
    final vocoderFile = File(paths.vocoderPath!);
    if (!vocoderFile.existsSync() || vocoderFile.lengthSync() == 0) {
      await _downloadSingleFile(
        url: _zipVoiceVocoderUrl,
        destPath: vocoderFile.path,
        label: 'Vocoder Vocos 24kHz (2/3)',
        progressStart: 0.62,
        progressEnd: 0.88,
        onProgress: onProgress,
      );
    }

    // 3. Build ZipVoice English IPA lexicon (reuse Kokoro's if already on disk).
    final lexOut = File(paths.lexiconPath!);
    if (!lexOut.existsSync() || lexOut.lengthSync() == 0) {
      final docs = await getApplicationDocumentsDirectory();
      final kokoroLex = File(
        p.join(
          docs.path,
          'models',
          'kokoro-int8-multi-lang-v1_0',
          'lexicon-us-en.txt',
        ),
      );
      final srcLexPath = kokoroLex.existsSync() && kokoroLex.lengthSync() > 0
          ? kokoroLex.path
          : p.join(paths.rootDir, 'lexicon-us-en.misaki.txt');

      if (!File(srcLexPath).existsSync()) {
        await _downloadSingleFile(
          url: _enMisakiLexiconUrl,
          destPath: srcLexPath,
          label: 'Diccionario fonético EN (3/3)',
          progressStart: 0.88,
          progressEnd: 0.94,
          onProgress: onProgress,
        );
      }

      onProgress?.call('Compilando diccionario IPA para ZipVoice...', 0.96);
      final tokensPath = paths.tokensPath!;
      final outPath = lexOut.path;
      await Isolate.run(
        () => ZipVoiceLexiconBuilder.buildLexiconFile(
          tokensPath: tokensPath,
          sourceMisakiLexiconPath: srcLexPath,
          outputLexiconPath: outPath,
        ),
      );
      if (srcLexPath != kokoroLex.path) {
        final tmpMisaki = File(srcLexPath);
        if (await tmpMisaki.exists()) {
          await tmpMisaki.delete();
        }
      }
    }

    if (!paths.exists) {
      throw StateError(
        'El paquete ${variant.archiveName} no contiene todos los archivos de ZipVoice.',
      );
    }

    onProgress?.call('${variant.label} listo offline.', 1.0);
    return paths;
  }

  Future<void> _downloadSingleFile({
    required String url,
    required String destPath,
    required String label,
    required double progressStart,
    required double progressEnd,
    void Function(String status, double? progress)? onProgress,
  }) async {
    final dest = File(destPath);
    await dest.parent.create(recursive: true);
    final part = File('$destPath.part');
    if (await part.exists()) await part.delete();

    onProgress?.call('Descargando $label...', progressStart);
    final uri = Uri.parse(url);
    final resp = await _http
        .send(http.Request('GET', uri))
        .timeout(const Duration(minutes: 10));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      await resp.stream.drain<void>();
      throw HttpException(
        'Error descargando $label (HTTP ${resp.statusCode})',
        uri: uri,
      );
    }

    final contentLength = resp.contentLength ?? 0;
    var received = 0;
    final sink = part.openWrite();
    try {
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (contentLength > 0) {
          final frac = (received / contentLength).clamp(0.0, 1.0);
          final overall = progressStart + frac * (progressEnd - progressStart);
          final mbDone = (received / (1024 * 1024)).toStringAsFixed(1);
          final mbTotal = (contentLength / (1024 * 1024)).toStringAsFixed(1);
          onProgress?.call(
            'Descargando $label ($mbDone / $mbTotal MB)...',
            overall,
          );
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    if (await dest.exists()) await dest.delete();
    await part.rename(dest.path);
  }

  Future<PocketModelPaths> _downloadNamedFiles({
    required String title,
    required Map<String, String> fileUrls,
    required PocketModelPaths paths,
    void Function(String status, double? progress)? onProgress,
  }) async {
    final targetDir = Directory(paths.rootDir);
    await targetDir.create(recursive: true);

    final entries = fileUrls.entries.toList();
    final totalFiles = entries.length;
    for (var i = 0; i < totalFiles; i++) {
      final fileName = entries[i].key;
      final url = Uri.parse(entries[i].value);
      final dest = File(p.join(paths.rootDir, fileName));
      if (dest.existsSync() && dest.lengthSync() > 0) continue;

      final part = File('${dest.path}.part');
      if (part.existsSync()) await part.delete();

      onProgress?.call(
        'Descargando $title ${i + 1}/$totalFiles: $fileName...',
        i / totalFiles,
      );

      final req = http.Request('GET', url);
      final resp = await _http.send(req).timeout(const Duration(minutes: 15));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.stream.drain<void>();
        throw HttpException(
          'Error descargando $fileName (HTTP ${resp.statusCode})',
          uri: url,
        );
      }

      final contentLength = resp.contentLength ?? 0;
      var received = 0;
      final sink = part.openWrite();
      try {
        await for (final chunk in resp.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (contentLength > 0) {
            final fileFrac = (received / contentLength).clamp(0.0, 1.0);
            final overall = (i + fileFrac) / totalFiles;
            onProgress?.call(
              'Descargando $title ${i + 1}/$totalFiles (${(fileFrac * 100).round()}%)...',
              overall,
            );
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      await part.rename(dest.path);
    }

    onProgress?.call('$title listo offline.', 1.0);
    return paths;
  }

  Future<PocketModelPaths> _downloadHaexFiles(
    String lang,
    PocketModelPaths paths, {
    void Function(String status, double? progress)? onProgress,
  }) async {
    final targetDir = Directory(paths.rootDir);
    await targetDir.create(recursive: true);

    final totalFiles = _haexRequiredFiles.length;
    for (var i = 0; i < totalFiles; i++) {
      final fileName = _haexRequiredFiles[i];
      final dest = File(p.join(paths.rootDir, fileName));
      if (dest.existsSync() && dest.lengthSync() > 0) continue;

      final url = Uri.parse('$_hfBaseUrl/$lang/$fileName');
      final part = File('${dest.path}.part');
      if (part.existsSync()) await part.delete();

      onProgress?.call(
        'Descargando Pocket Multilingüe (${lang.toUpperCase()}) ${i + 1}/$totalFiles: $fileName...',
        i / totalFiles,
      );

      final req = http.Request('GET', url);
      final resp = await _http.send(req).timeout(const Duration(minutes: 10));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.stream.drain<void>();
        throw HttpException(
          'Error descargando $fileName (HTTP ${resp.statusCode})',
          uri: url,
        );
      }

      final contentLength = resp.contentLength ?? 0;
      var received = 0;
      final sink = part.openWrite();
      try {
        await for (final chunk in resp.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (contentLength > 0) {
            final fileFrac = (received / contentLength).clamp(0.0, 1.0);
            final overall = (i + fileFrac) / totalFiles;
            onProgress?.call(
              'Descargando Pocket Multilingüe (${lang.toUpperCase()}) ${i + 1}/$totalFiles (${(fileFrac * 100).round()}%)...',
              overall,
            );
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      await part.rename(dest.path);
    }

    onProgress?.call(
      'Pocket Multilingüe (${lang.toUpperCase()}) listo offline.',
      1.0,
    );
    return paths;
  }

  Future<void> deleteModel(
    String language, {
    PocketModelVariant variant = PocketModelVariant.sherpaFp32En,
  }) async {
    final paths = await resolvePaths(language, variant: variant);
    final dir = Directory(paths.rootDir);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}

void _extractTarBz2Sync(String archivePath, String targetDir) {
  final compressed = File(archivePath).readAsBytesSync();
  final tarBytes = BZip2Decoder().decodeBytes(compressed);
  final archive = TarDecoder().decodeBytes(tarBytes);

  for (final file in archive) {
    final outPath = p.join(targetDir, file.name);
    if (file.isFile) {
      final outFile = File(outPath);
      outFile.parent.createSync(recursive: true);
      outFile.writeAsBytesSync(file.content as List<int>, flush: true);
    } else {
      Directory(outPath).createSync(recursive: true);
    }
  }
}
