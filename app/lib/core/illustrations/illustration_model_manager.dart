import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'illustration_models.dart';

/// Manages on-demand downloading and local storage of verified commercial-safe
/// GGUF diffusion checkpoints (`CreativeML-OpenRAIL-M`) for `stable-diffusion.cpp`.
class IllustrationModelManager {
  IllustrationModelManager({
    http.Client? httpClient,
    Future<Directory> Function()? docsDirProvider,
  }) : _http = httpClient ?? http.Client(),
       _docsDirProvider = docsDirProvider ?? getApplicationDocumentsDirectory;

  final http.Client _http;
  final Future<Directory> Function() _docsDirProvider;

  Future<String> resolveModelPath([
    IllustrationModelVariant variant = IllustrationModelVariant.tinySdOpenRail,
  ]) async {
    final docs = await _docsDirProvider();
    return p.join(docs.path, 'models', 'illustrations', variant.fileName);
  }

  Future<bool> isModelReady([
    IllustrationModelVariant variant = IllustrationModelVariant.tinySdOpenRail,
  ]) async {
    final file = File(await resolveModelPath(variant));
    return file.existsSync() && file.lengthSync() > 1024 * 1024;
  }

  Future<String> ensureModelReady({
    IllustrationModelVariant variant = IllustrationModelVariant.tinySdOpenRail,
    void Function(String status, double? progress)? onProgress,
  }) async {
    final destPath = await resolveModelPath(variant);
    final dest = File(destPath);
    if (dest.existsSync() && dest.lengthSync() > 1024 * 1024) {
      return destPath;
    }

    await dest.parent.create(recursive: true);
    final part = File('$destPath.part');
    if (await part.exists()) {
      await part.delete();
    }

    onProgress?.call('Descargando ${variant.label}...', 0.0);
    final uri = Uri.parse(variant.downloadUrl);
    final resp = await _http
        .send(http.Request('GET', uri))
        .timeout(const Duration(minutes: 20));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      await resp.stream.drain<void>();
      throw HttpException(
        'Error descargando ${variant.label} (HTTP ${resp.statusCode})',
        uri: uri,
      );
    }

    final totalBytes = resp.contentLength ?? 0;
    var receivedBytes = 0;
    final sink = part.openWrite();
    try {
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        receivedBytes += chunk.length;
        if (totalBytes > 0) {
          final frac = (receivedBytes / totalBytes).clamp(0.0, 1.0);
          final mbDone = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
          final mbTotal = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
          onProgress?.call(
            'Descargando Tiny-SD ($mbDone / $mbTotal MB)...',
            frac,
          );
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    if (await dest.exists()) {
      await dest.delete();
    }
    await part.rename(destPath);
    onProgress?.call('${variant.label} listo offline.', 1.0);
    return destPath;
  }

  Future<void> deleteModel([
    IllustrationModelVariant variant = IllustrationModelVariant.tinySdOpenRail,
  ]) async {
    final file = File(await resolveModelPath(variant));
    if (await file.exists()) {
      await file.delete();
    }
  }
}
