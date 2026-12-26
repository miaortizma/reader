import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import 'local_kokoro_tts_service.dart';
import 'local_pdf_processor.dart';
import 'pocket_model_manager.dart';
import 'wav_utils.dart';

/// Runs quantized Pocket TTS INT8 (`OfflineTtsPocketModelConfig` in
/// `sherpa_onnx >= 2.0.4`) 100% offline inside a persistent warm background
/// Dart [Isolate] with LRU-1 language swapping (EN <-> ES) and built-in C++
/// voice embedding caching (`voiceEmbeddingCacheCapacity: 50`).
class LocalPocketTtsService {
  Isolate? _workerIsolate;
  SendPort? _workerSendPort;
  Future<SendPort>? _startingFuture;

  Future<SendPort> _ensureWorker() {
    if (_workerSendPort != null) return Future.value(_workerSendPort!);
    if (_startingFuture != null) return _startingFuture!;

    final completer = Completer<SendPort>();
    _startingFuture = completer.future;

    final readyPort = ReceivePort();
    Isolate.spawn(_pocketWorkerEntry, readyPort.sendPort).then((iso) {
      _workerIsolate = iso;
      readyPort.first.then((msg) {
        readyPort.close();
        if (msg is SendPort) {
          _workerSendPort = msg;
          completer.complete(msg);
        } else {
          _startingFuture = null;
          completer.completeError(
            StateError('Pocket TTS worker failed to start: $msg'),
          );
        }
      });
    }).catchError((Object err, StackTrace st) {
      readyPort.close();
      _startingFuture = null;
      completer.completeError(err, st);
    });

    return completer.future;
  }

  Future<LocalSynthesisResult> synthesizeBatch({
    required PocketModelPaths modelPaths,
    required List<String> chunkTexts,
    required String referenceWavPath,
    required String outputWavPath,
    double speed = 1.0,
    int numThreads = 6,
  }) async {
    final sendPort = await _ensureWorker();
    final replyPort = ReceivePort();
    sendPort.send({
      'cmd': 'synthesize',
      'replyPort': replyPort.sendPort,
      'language': modelPaths.language,
      'lmMainPath': modelPaths.lmMainPath,
      'lmFlowPath': modelPaths.lmFlowPath,
      'encoderPath': modelPaths.encoderPath,
      'decoderPath': modelPaths.decoderPath,
      'textConditionerPath': modelPaths.textConditionerPath,
      'vocabJsonPath': modelPaths.vocabJsonPath,
      'tokenScoresJsonPath': modelPaths.tokenScoresJsonPath,
      'chunkTexts': chunkTexts,
      'referenceWavPath': referenceWavPath,
      'outputWavPath': outputWavPath,
      'speed': speed,
      'numThreads': numThreads,
    });

    final response = await replyPort.first;
    replyPort.close();

    if (response is Map && response['ok'] == true) {
      final rawTimings = (response['chunkTimings'] as List<dynamic>? ?? const [])
          .cast<Map<String, dynamic>>();
      return LocalSynthesisResult(
        outputPath: response['outputPath'] as String,
        durationSec: (response['durationSec'] as num).toDouble(),
        sampleRate: response['sampleRate'] as int,
        chunkTimings: rawTimings,
      );
    }
    final err = response is Map ? response['error'] : response;
    throw StateError('Error en Pocket TTS local: $err');
  }

  /// Cleans punctuation/quotes and breaks long multi-sentence batches into short
  /// utterances (<= 115 chars) so Pocket TTS's autoregressive INT8 LM resets its
  /// KV-cache frequently and never diverges into mid-utterance static/screech.
  static List<String> preparePocketUtterances(String rawText) {
    final cleaned = rawText
        .replaceAll(RegExp(r'[“”«»"]'), '')
        .replaceAll('’', "'")
        .replaceAll('‘', "'")
        .replaceAll(RegExp(r'\s+([,.;:!?])'), r'$1')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
    if (cleaned.isEmpty) return const [];
    return LocalPdfProcessor.splitIntoTtsChunks(
      cleaned,
      maxChars: 115,
      minChars: 35,
    );
  }

  void dispose() {
    _workerSendPort?.send({'cmd': 'dispose'});
    _workerIsolate?.kill(priority: Isolate.immediate);
    _workerIsolate = null;
    _workerSendPort = null;
    _startingFuture = null;
  }
}

void _pocketWorkerEntry(SendPort mainPort) {
  final receivePort = ReceivePort();
  mainPort.send(receivePort.sendPort);

  var bindingsInitialized = false;
  sherpa_onnx.OfflineTts? cachedTts;
  String? cachedModelKey;
  String? cachedRefPath;
  DecodedWav? cachedRefWav;

  receivePort.listen((dynamic message) {
    if (message is! Map) return;
    final cmd = message['cmd'] as String?;

    if (cmd == 'dispose') {
      cachedTts?.free();
      cachedTts = null;
      cachedModelKey = null;
      cachedRefPath = null;
      cachedRefWav = null;
      receivePort.close();
      return;
    }

    if (cmd != 'synthesize') return;
    final replyPort = message['replyPort'] as SendPort;

    try {
      if (!bindingsInitialized) {
        sherpa_onnx.initBindings();
        bindingsInitialized = true;
      }

      final lmMainPath = message['lmMainPath'] as String;
      final lmFlowPath = message['lmFlowPath'] as String;
      final encoderPath = message['encoderPath'] as String;
      final decoderPath = message['decoderPath'] as String;
      final textConditionerPath = message['textConditionerPath'] as String;
      final vocabJsonPath = message['vocabJsonPath'] as String;
      final tokenScoresJsonPath = message['tokenScoresJsonPath'] as String;
      final numThreads = message['numThreads'] as int;
      final modelKey = '$lmMainPath|$numThreads';

      if (cachedTts == null || cachedModelKey != modelKey) {
        cachedTts?.free();
        final config = sherpa_onnx.OfflineTtsConfig(
          model: sherpa_onnx.OfflineTtsModelConfig(
            pocket: sherpa_onnx.OfflineTtsPocketModelConfig(
              lmFlow: lmFlowPath,
              lmMain: lmMainPath,
              encoder: encoderPath,
              decoder: decoderPath,
              textConditioner: textConditionerPath,
              vocabJson: vocabJsonPath,
              tokenScoresJson: tokenScoresJsonPath,
              voiceEmbeddingCacheCapacity: 50,
            ),
            numThreads: numThreads,
            debug: false,
            provider: 'cpu',
          ),
        );
        cachedTts = sherpa_onnx.OfflineTts(config);
        cachedModelKey = modelKey;
      }

      final refPath = message['referenceWavPath'] as String;
      if (cachedRefWav == null || cachedRefPath != refPath) {
        final rawBytes = File(refPath).readAsBytesSync();
        final trimmed = WavUtils.prepareReferenceAudio(
          WavUtils.decodePcm16Wav(rawBytes),
          maxSeconds: 10.0,
        );
        // Scale reference gently to ~0.75 peak so Mimi encoder never clips.
        final scaled = Float32List(trimmed.samples.length);
        for (var k = 0; k < trimmed.samples.length; k++) {
          scaled[k] = (trimmed.samples[k] * 0.82).clamp(-0.95, 0.95);
        }
        cachedRefWav = DecodedWav(
          samples: scaled,
          sampleRate: trimmed.sampleRate,
        );
        cachedRefPath = refPath;
      }

      final refWav = cachedRefWav!;
      final chunkTexts = (message['chunkTexts'] as List<dynamic>).cast<String>();
      final outputWavPath = message['outputWavPath'] as String;
      final speed = (message['speed'] as num).toDouble();

      final tts = cachedTts!;
      var sampleRate = 24000;
      final allSamples = <double>[];
      final chunkTimings = <Map<String, dynamic>>[];

      for (var i = 0; i < chunkTexts.length; i++) {
        final rawText = chunkTexts[i].trim();
        if (rawText.isEmpty) continue;

        final utterances = LocalPocketTtsService.preparePocketUtterances(
          rawText,
        );
        if (utterances.isEmpty) continue;

        final startSec = allSamples.length / sampleRate;
        var producedAny = false;

        for (var u = 0; u < utterances.length; u++) {
          final audio = tts.generateWithConfig(
            text: utterances[u],
            config: sherpa_onnx.OfflineTtsGenerationConfig(
              speed: speed,
              numSteps: 10,
              referenceAudio: refWav.samples,
              referenceSampleRate: refWav.sampleRate,
              extra: const {
                'max_reference_audio_len': 10.0,
                'seed': 42,
              },
            ),
          );

          if (audio.sampleRate > 0) {
            sampleRate = audio.sampleRate;
          }
          if (audio.samples.isNotEmpty) {
            producedAny = true;
            for (var s = 0; s < audio.samples.length; s++) {
              final sample = audio.samples[s];
              // Scrub NaN/Inf/runaway spikes from INT8 flow-matching layers.
              allSamples.add(
                sample.isFinite ? sample.clamp(-0.95, 0.95) : 0.0,
              );
            }
            if (u < utterances.length - 1) {
              final shortPause = (sampleRate * 0.16).round();
              for (var p = 0; p < shortPause; p++) {
                allSamples.add(0.0);
              }
            }
          }
        }

        if (producedAny) {
          final endSec = allSamples.length / sampleRate;
          chunkTimings.add({
            'start_sec': startSec,
            'end_sec': endSec,
            'text': rawText,
          });
          if (i < chunkTexts.length - 1) {
            final pauseCount = (sampleRate * 0.28).round();
            for (var p = 0; p < pauseCount; p++) {
              allSamples.add(0.0);
            }
          }
        }
      }

      if (allSamples.isEmpty) {
        throw StateError('Pocket TTS no generó muestras de audio para este fragmento.');
      }

      final combined = Float32List.fromList(allSamples);
      final wavBytes = WavUtils.encodePcm16Wav(combined, sampleRate);
      final outFile = File(outputWavPath);
      outFile.parent.createSync(recursive: true);
      outFile.writeAsBytesSync(wavBytes, flush: true);

      replyPort.send({
        'ok': true,
        'outputPath': outputWavPath,
        'durationSec': combined.length / sampleRate,
        'sampleRate': sampleRate,
        'chunkTimings': chunkTimings,
      });
    } catch (e) {
      replyPort.send({'ok': false, 'error': e.toString()});
    }
  });
}
