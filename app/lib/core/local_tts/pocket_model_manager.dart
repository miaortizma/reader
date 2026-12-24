import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class PocketModelPaths {
  const PocketModelPaths({
    required this.language,
    required this.rootDir,
    required this.lmMainPath,
    required this.lmFlowPath,
    required this.encoderPath,
    required this.decoderPath,
    required this.textConditionerPath,
    required this.vocabJsonPath,
    required this.tokenScoresJsonPath,
  });

  final String language;
  final String rootDir;
  final String lmMainPath;
  final String lmFlowPath;
  final String encoderPath;
  final String decoderPath;
  final String textConditionerPath;
  final String vocabJsonPath;
  final String tokenScoresJsonPath;

  bool get exists =>
      File(lmMainPath).existsSync() &&
      File(lmFlowPath).existsSync() &&
      File(encoderPath).existsSync() &&
      File(decoderPath).existsSync() &&
      File(textConditionerPath).existsSync() &&
      File(vocabJsonPath).existsSync() &&
      File(tokenScoresJsonPath).existsSync();
}

/// Manages on-demand download & local storage of INT8 Pocket TTS voice-cloning
/// model packs (`en` and `es`) from `haex-space/pocket-tts-sherpa-onnx`.
class PocketModelManager {
  PocketModelManager({http.Client? httpClient})
    : _http = httpClient ?? http.Client();

  static const supportedLanguages = ['es', 'en'];

  static const _hfBaseUrl =
      'https://huggingface.co/haex-space/pocket-tts-sherpa-onnx/resolve/main';

  static const _requiredFiles = [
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

  Future<Directory> _modelsRoot() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory(p.join(docs.path, 'models', 'pocket_tts'));
  }

  Future<PocketModelPaths> resolvePaths(String language) async {
    final lang = normalizeLanguage(language);
    final root = await _modelsRoot();
    final dir = p.join(root.path, lang);
    return PocketModelPaths(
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

  Future<bool> isModelReady(String language) async {
    final paths = await resolvePaths(language);
    return paths.exists;
  }

  Future<PocketModelPaths> ensureModelReady(
    String language, {
    void Function(String status, double? progress)? onProgress,
  }) async {
    final lang = normalizeLanguage(language);
    final paths = await resolvePaths(lang);
    if (paths.exists) return paths;

    final dir = Directory(paths.rootDir);
    await dir.create(recursive: true);

    final totalFiles = _requiredFiles.length;
    for (var i = 0; i < totalFiles; i++) {
      final fileName = _requiredFiles[i];
      final target = File(p.join(paths.rootDir, fileName));
      if (target.existsSync() && target.lengthSync() > 0) {
        continue;
      }

      final url = Uri.parse('$_hfBaseUrl/$lang/$fileName');
      onProgress?.call(
        'Descargando Pocket TTS (${lang.toUpperCase()}) ${i + 1}/$totalFiles: $fileName',
        i / totalFiles,
      );

      final req = http.Request('GET', url);
      final resp = await _http.send(req);
      if (resp.statusCode != 200) {
        throw HttpException(
          'No se pudo descargar $fileName (HTTP ${resp.statusCode})',
          uri: url,
        );
      }

      final partFile = File('${target.path}.part');
      final contentLen = resp.contentLength ?? 0;
      var received = 0;
      final sink = partFile.openWrite();
      try {
        await for (final chunk in resp.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (contentLen > 0) {
            final fileFrac = (received / contentLen).clamp(0.0, 1.0);
            final overall = (i + fileFrac) / totalFiles;
            onProgress?.call(
              'Descargando Pocket TTS (${lang.toUpperCase()}) ${(overall * 100).round()}%',
              overall,
            );
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (target.existsSync()) {
        await target.delete();
      }
      await partFile.rename(target.path);
    }

    onProgress?.call(
      'Pocket TTS (${lang.toUpperCase()}) listo offline.',
      1.0,
    );
    return paths;
  }

  Future<void> deleteModel(String language) async {
    final paths = await resolvePaths(language);
    final dir = Directory(paths.rootDir);
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
  }
}
