import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import 'english_phonemizer.dart';
import 'kokoro_model_manager.dart';
import 'spanish_phonemizer.dart';

class LocalSynthesisResult {
  const LocalSynthesisResult({
    required this.outputPath,
    required this.durationSec,
    required this.sampleRate,
    this.chunkTimings = const [],
  });

  final String outputPath;
  final double durationSec;
  final int sampleRate;
  final List<Map<String, dynamic>> chunkTimings;
}

/// Runs quantized Kokoro-82M INT8 (`sherpa_onnx >= 2.0.4`, ONNX Runtime 1.24.4+)
/// completely offline inside a **persistent warm background Dart [Isolate]**.
/// Keeping `OfflineTts` alive across batches eliminates the 3-6s ONNX model
/// reload overhead on every batch and makes double-tap section jumps snappy.
class LocalKokoroTtsService {
  Isolate? _workerIsolate;
  SendPort? _workerSendPort;
  Future<SendPort>? _startingFuture;

  /// Speaker ID (`sid`) map for `kokoro-int8-multi-lang-v1_0` (53 speakers).
  static const Map<String, int> speakerNameToSid = {
    'af_alloy': 0,
    'af_aoede': 1,
    'af_bella': 2,
    'af_heart': 3,
    'af_jessica': 4,
    'af_kore': 5,
    'af_nicole': 6,
    'af_nova': 7,
    'af_river': 8,
    'af_sarah': 9,
    'af_sky': 10,
    'am_adam': 11,
    'am_echo': 12,
    'am_eric': 13,
    'am_fenrir': 14,
    'am_liam': 15,
    'am_michael': 16,
    'am_onyx': 17,
    'am_puck': 18,
    'am_santa': 19,
    'bf_alice': 20,
    'bf_emma': 21,
    'bf_isabella': 22,
    'bf_lily': 23,
    'bm_daniel': 24,
    'bm_fable': 25,
    'bm_george': 26,
    'bm_lewis': 27,
    'ef_dora': 28,
    'em_alex': 29,
  };

  static int resolveSpeakerId({
    required String voice,
    required String language,
  }) {
    final cleaned = voice.trim().toLowerCase();
    if (cleaned.isNotEmpty) {
      final parsedInt = int.tryParse(cleaned);
      if (parsedInt != null && parsedInt >= 0 && parsedInt < 53) {
        return parsedInt;
      }
      final mapped = speakerNameToSid[cleaned];
      if (mapped != null) return mapped;
    }
    return language.toLowerCase().startsWith('en') ? 3 : 28; // af_heart / ef_dora
  }

  Future<SendPort> _ensureWorker() {
    if (_workerSendPort != null) return Future.value(_workerSendPort!);
    if (_startingFuture != null) return _startingFuture!;

    final completer = Completer<SendPort>();
    _startingFuture = completer.future;

    final readyPort = ReceivePort();
    Isolate.spawn(_kokoroWorkerEntry, readyPort.sendPort).then((iso) {
      _workerIsolate = iso;
      readyPort.first.then((msg) {
        readyPort.close();
        if (msg is SendPort) {
          _workerSendPort = msg;
          completer.complete(msg);
        } else {
          _startingFuture = null;
          completer.completeError(
            StateError('El worker de Kokoro no devolvió un SendPort válido.'),
          );
        }
      });
    }).catchError((Object e, StackTrace st) {
      readyPort.close();
      _startingFuture = null;
      completer.completeError(e, st);
    });

    return completer.future;
  }

  /// Synthesizes [chunkTexts] into a single WAV file at [outputWavPath] inside
  /// the persistent warm background isolate.
  Future<LocalSynthesisResult> synthesizeBatch({
    required KokoroModelPaths modelPaths,
    required List<String> chunkTexts,
    required String language,
    required String voice,
    required String outputWavPath,
    int numThreads = 6,
    double speed = 1.0,
    int pauseMs = 260,
  }) async {
    final sid = resolveSpeakerId(voice: voice, language: language);
    final isSpanish = language.toLowerCase().startsWith('es');
    final sendPort = await _ensureWorker();

    final replyPort = ReceivePort();
    final req = _IsolateSynthesisRequest(
      modelPath: modelPaths.modelPath,
      voicesPath: modelPaths.voicesPath,
      tokensPath: modelPaths.tokensPath,
      lexiconUsEnPath: modelPaths.lexiconUsEnPath,
      lexiconGbEnPath: modelPaths.lexiconGbEnPath,
      chunkTexts: chunkTexts,
      sid: sid,
      isSpanish: isSpanish,
      outputWavPath: outputWavPath,
      numThreads: numThreads,
      speed: speed,
      pauseMs: pauseMs,
      replyPort: replyPort.sendPort,
    );

    sendPort.send(req);
    final response = await replyPort.first;
    replyPort.close();

    if (response is LocalSynthesisResult) {
      return response;
    }
    if (response is _IsolateErrorResponse) {
      throw StateError(response.message);
    }
    throw StateError('Respuesta inesperada del worker local de Kokoro.');
  }

  /// Releases the warm ONNX model and shuts down the background isolate.
  void dispose() {
    _workerSendPort?.send(const _IsolateShutdownRequest());
    _workerSendPort = null;
    _startingFuture = null;
    _workerIsolate?.kill(priority: Isolate.beforeNextEvent);
    _workerIsolate = null;
  }
}

class _IsolateShutdownRequest {
  const _IsolateShutdownRequest();
}

class _IsolateErrorResponse {
  const _IsolateErrorResponse(this.message);
  final String message;
}

class _IsolateSynthesisRequest {
  const _IsolateSynthesisRequest({
    required this.modelPath,
    required this.voicesPath,
    required this.tokensPath,
    required this.lexiconUsEnPath,
    required this.lexiconGbEnPath,
    required this.chunkTexts,
    required this.sid,
    required this.isSpanish,
    required this.outputWavPath,
    required this.numThreads,
    required this.speed,
    required this.pauseMs,
    required this.replyPort,
  });

  final String modelPath;
  final String voicesPath;
  final String tokensPath;
  final String lexiconUsEnPath;
  final String lexiconGbEnPath;
  final List<String> chunkTexts;
  final int sid;
  final bool isSpanish;
  final String outputWavPath;
  final int numThreads;
  final double speed;
  final int pauseMs;
  final SendPort replyPort;
}

void _kokoroWorkerEntry(SendPort mainSendPort) {
  sherpa_onnx.initBindings();
  final inbox = ReceivePort();
  mainSendPort.send(inbox.sendPort);

  sherpa_onnx.OfflineTts? cachedTts;
  String? cachedConfigKey;
  Set<int>? cachedTokenCodepoints;
  String? cachedTokensPath;
  Map<String, String>? cachedEnglishLexicon;
  String? cachedLexiconKey;

  inbox.listen((message) {
    if (message is _IsolateShutdownRequest) {
      cachedTts?.free();
      cachedTts = null;
      inbox.close();
      return;
    }
    if (message is! _IsolateSynthesisRequest) return;

    try {
      final configKey =
          '${message.modelPath}|${message.isSpanish ? 'es' : 'en'}|${message.numThreads}';
      if (cachedTts == null || cachedConfigKey != configKey) {
        cachedTts?.free();
        final lexicons = <String>[
          if (File(message.lexiconUsEnPath).existsSync()) message.lexiconUsEnPath,
          if (File(message.lexiconGbEnPath).existsSync()) message.lexiconGbEnPath,
        ].join(',');

        final kokoroConfig = sherpa_onnx.OfflineTtsKokoroModelConfig(
          model: message.modelPath,
          voices: message.voicesPath,
          tokens: message.tokensPath,
          lexicon: lexicons,
          lang: message.isSpanish ? 'es' : 'en',
        );
        final ttsConfig = sherpa_onnx.OfflineTtsConfig(
          model: sherpa_onnx.OfflineTtsModelConfig(
            kokoro: kokoroConfig,
            numThreads: message.numThreads,
            debug: false,
            provider: 'cpu',
          ),
          maxNumSentences: 1,
        );
        cachedTts = sherpa_onnx.OfflineTts(ttsConfig);
        cachedConfigKey = configKey;
      }

      if (cachedTokensPath != message.tokensPath) {
        cachedTokenCodepoints = _loadTokenCodepoints(message.tokensPath);
        cachedTokensPath = message.tokensPath;
      }

      if (!message.isSpanish) {
        final lexKey = '${message.lexiconUsEnPath}|${message.lexiconGbEnPath}';
        if (cachedLexiconKey != lexKey || cachedEnglishLexicon == null) {
          cachedEnglishLexicon = EnglishPhonemizer.loadLexiconFiles([
            message.lexiconUsEnPath,
            message.lexiconGbEnPath,
          ]);
          cachedLexiconKey = lexKey;
        }
      }

      final result = _synthesizeWithWarmTts(
        tts: cachedTts!,
        req: message,
        validCodepoints: cachedTokenCodepoints,
        englishLexicon: cachedEnglishLexicon ?? const {},
      );
      message.replyPort.send(result);
    } catch (e) {
      message.replyPort.send(_IsolateErrorResponse(e.toString()));
    }
  });
}

LocalSynthesisResult _synthesizeWithWarmTts({
  required sherpa_onnx.OfflineTts tts,
  required _IsolateSynthesisRequest req,
  required Set<int>? validCodepoints,
  required Map<String, String> englishLexicon,
}) {
  final allSamples = <double>[];
  final timings = <Map<String, dynamic>>[];
  var sampleRate = 24000;
  var cursorSec = 0.0;

  for (var i = 0; i < req.chunkTexts.length; i++) {
    final text = req.chunkTexts[i].trim();
    if (text.isEmpty) continue;

    final List<List<int>> codepoints;
    if (req.isSpanish) {
      codepoints = SpanishPhonemizer.toCodepoints(
        text,
        validCodepoints: validCodepoints,
      );
    } else {
      codepoints = EnglishPhonemizer.toCodepoints(
        text,
        lexicon: englishLexicon,
        validCodepoints: validCodepoints,
      );
    }
    if (codepoints.isEmpty) continue;

    final audio = tts.generateWithConfig(
      text: '',
      config: sherpa_onnx.OfflineTtsGenerationConfig(
        sid: req.sid,
        speed: req.speed,
        phonemeCodepoints: codepoints,
      ),
    );

    if (audio.sampleRate > 0) sampleRate = audio.sampleRate;
    if (audio.samples.isNotEmpty) {
      final chunkDur = audio.samples.length / sampleRate;
      timings.add({
        'start_sec': double.parse(cursorSec.toStringAsFixed(3)),
        'end_sec': double.parse((cursorSec + chunkDur).toStringAsFixed(3)),
        'text': text,
      });
      cursorSec += chunkDur;
      for (var s = 0; s < audio.samples.length; s++) {
        allSamples.add(audio.samples[s]);
      }
      if (i < req.chunkTexts.length - 1 && req.pauseMs > 0) {
        final pauseLen = (sampleRate * req.pauseMs / 1000.0).round();
        for (var p = 0; p < pauseLen; p++) {
          allSamples.add(0.0);
        }
        cursorSec += req.pauseMs / 1000.0;
      }
    }
  }

  if (allSamples.isEmpty) {
    throw StateError('Kokoro local no generó muestras de audio para este lote.');
  }

  final outFile = File(req.outputWavPath);
  outFile.parent.createSync(recursive: true);
  final tmpPath = '${req.outputWavPath}.part';

  final ok = sherpa_onnx.writeWave(
    filename: tmpPath,
    samples: Float32List.fromList(allSamples),
    sampleRate: sampleRate,
  );
  if (!ok) {
    throw StateError('No se pudo escribir el archivo WAV en $tmpPath');
  }
  File(tmpPath).renameSync(req.outputWavPath);

  return LocalSynthesisResult(
    outputPath: req.outputWavPath,
    durationSec: allSamples.length / sampleRate,
    sampleRate: sampleRate,
    chunkTimings: timings,
  );
}

Set<int> _loadTokenCodepoints(String tokensPath) {
  final set = <int>{};
  final file = File(tokensPath);
  if (!file.existsSync()) return set;
  for (final line in file.readAsLinesSync()) {
    if (line.isEmpty) continue;
    final spaceIdx = line.lastIndexOf(' ');
    final tokenStr = spaceIdx > 0 ? line.substring(0, spaceIdx) : line;
    if (tokenStr.runes.length == 1) {
      set.add(tokenStr.runes.first);
    }
  }
  return set;
}
