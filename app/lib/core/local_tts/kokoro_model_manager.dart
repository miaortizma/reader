import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class KokoroModelPaths {
  const KokoroModelPaths({
    required this.rootDir,
    required this.modelPath,
    required this.voicesPath,
    required this.tokensPath,
    required this.lexiconUsEnPath,
    required this.lexiconGbEnPath,
  });

  final String rootDir;
  final String modelPath;
  final String voicesPath;
  final String tokensPath;
  final String lexiconUsEnPath;
  final String lexiconGbEnPath;

  bool get allRequiredExist =>
      File(modelPath).existsSync() &&
      File(voicesPath).existsSync() &&
      File(tokensPath).existsSync();
}

/// Manages on-demand downloading and extraction of the quantized
/// `kokoro-int8-multi-lang-v1_0` (~132 MB) ONNX model into local app storage
/// so the Android APK stays small while running 100% offline once downloaded.
class KokoroModelManager {
  KokoroModelManager({
    Future<Directory> Function()? docsDirProvider,
    http.Client? httpClient,
  }) : _docsDirProvider = docsDirProvider ?? getApplicationDocumentsDirectory,
       _httpClient = httpClient ?? http.Client();

  static const String modelArchiveName = 'kokoro-int8-multi-lang-v1_0';
  static const String downloadUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-int8-multi-lang-v1_0.tar.bz2';

  final Future<Directory> Function() _docsDirProvider;
  final http.Client _httpClient;

  Future<KokoroModelPaths> getPaths() async {
    final docs = await _docsDirProvider();
    final root = p.join(docs.path, 'models', modelArchiveName);
    return KokoroModelPaths(
      rootDir: root,
      modelPath: p.join(root, 'model.int8.onnx'),
      voicesPath: p.join(root, 'voices.bin'),
      tokensPath: p.join(root, 'tokens.txt'),
      lexiconUsEnPath: p.join(root, 'lexicon-us-en.txt'),
      lexiconGbEnPath: p.join(root, 'lexicon-gb-en.txt'),
    );
  }

  Future<bool> isModelReady() async {
    final paths = await getPaths();
    return paths.allRequiredExist;
  }

  /// Downloads and extracts `kokoro-int8-multi-lang-v1_0.tar.bz2` if not already
  /// present. Emits human-readable status updates and fraction `[0.0, 1.0]`.
  Future<KokoroModelPaths> ensureModelReady({
    void Function(String status, double? progress)? onProgress,
  }) async {
    final paths = await getPaths();
    if (paths.allRequiredExist) {
      return paths;
    }

    final modelsParent = Directory(p.dirname(paths.rootDir));
    await modelsParent.create(recursive: true);

    final tmpArchive = File(p.join(modelsParent.path, '$modelArchiveName.tar.bz2.part'));
    if (await tmpArchive.exists()) {
      await tmpArchive.delete();
    }

    onProgress?.call('Descargando modelo local Kokoro-82M INT8 (~132 MB)...', 0.0);

    final req = http.Request('GET', Uri.parse(downloadUrl));
    final streamed = await _httpClient.send(req).timeout(const Duration(minutes: 10));
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      await streamed.stream.drain<void>();
      throw HttpException(
        'Error descargando modelo Kokoro (HTTP ${streamed.statusCode})',
        uri: Uri.parse(downloadUrl),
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
            'Descargando Kokoro-82M INT8 ($mbDone / $mbTotal MB)...',
            frac * 0.85,
          );
        }
      }
    } finally {
      await sink.close();
    }

    onProgress?.call('Descomprimiendo modelo Kokoro-82M INT8...', 0.9);
    await Isolate.run(() => _extractTarBz2Sync(tmpArchive.path, modelsParent.path));

    if (await tmpArchive.exists()) {
      await tmpArchive.delete();
    }

    if (!paths.allRequiredExist) {
      throw StateError(
        'El archivo descargado de Kokoro no contiene model.int8.onnx / voices.bin / tokens.txt.',
      );
    }

    onProgress?.call('Modelo Kokoro-82M INT8 listo offline.', 1.0);
    return paths;
  }

  Future<void> deleteModel() async {
    final paths = await getPaths();
    final dir = Directory(paths.rootDir);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}

void _extractTarBz2Sync(String archivePath, String destinationDir) {
  final compressedBytes = File(archivePath).readAsBytesSync();
  final tarBytes = BZip2Decoder().decodeBytes(compressedBytes);
  final archive = TarDecoder().decodeBytes(tarBytes);

  for (final file in archive) {
    final outPath = p.normalize(p.join(destinationDir, file.name));
    if (!p.isWithin(destinationDir, outPath)) {
      continue;
    }
    if (file.isFile) {
      final outFile = File(outPath);
      outFile.parent.createSync(recursive: true);
      outFile.writeAsBytesSync(file.content as List<int>);
    } else {
      Directory(outPath).createSync(recursive: true);
    }
  }
}
