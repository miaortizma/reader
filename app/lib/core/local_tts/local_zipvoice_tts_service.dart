import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import 'local_kokoro_tts_service.dart';
import 'local_pdf_processor.dart';
import 'pocket_model_manager.dart';
import 'wav_utils.dart';
import 'zipvoice_lexicon_builder.dart';

/// Runs `k2-fsa/sherpa-onnx` ZipVoice Distill INT8 (`OfflineTtsZipVoiceModelConfig`)
/// 100% offline inside a persistent warm background Dart [Isolate] for fast
/// zero-shot English voice cloning.
class LocalZipVoiceTtsService {
  Isolate? _workerIsolate;
  SendPort? _workerSendPort;
  Future<SendPort>? _startingFuture;

  Future<SendPort> _ensureWorker() {
    if (_workerSendPort != null) return Future.value(_workerSendPort!);
    if (_startingFuture != null) return _startingFuture!;

    final completer = Completer<SendPort>();
    _startingFuture = completer.future;

    final readyPort = ReceivePort();
    Isolate.spawn(_zipVoiceWorkerEntry, readyPort.sendPort).then((iso) {
      _workerIsolate = iso;
      readyPort.first.then((msg) {
        readyPort.close();
        if (msg is SendPort) {
          _workerSendPort = msg;
          completer.complete(msg);
        } else {
          _startingFuture = null;
          completer.completeError(
            StateError('ZipVoice TTS worker failed to start: $msg'),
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
    String referenceText = kDefaultEnglishVoiceScript,
    double speed = 1.0,
    int numThreads = 6,
  }) async {
    final sendPort = await _ensureWorker();
    final replyPort = ReceivePort();
    sendPort.send({
      'cmd': 'synthesize',
      'replyPort': replyPort.sendPort,
      'tokensPath': modelPaths.tokensPath ?? '',
      'encoderPath': modelPaths.encoderPath,
      'decoderPath': modelPaths.decoderPath,
      'vocoderPath': modelPaths.vocoderPath ?? '',
      'lexiconPath': modelPaths.lexiconPath ?? '',
      'chunkTexts': chunkTexts,
      'referenceWavPath': referenceWavPath,
      'referenceText': referenceText,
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
    throw StateError('Error en ZipVoice TTS local: $err');
  }

  /// Splits long batches into clean, normalized utterances for ZipVoice.
  static List<String> prepareZipVoiceUtterances(String rawText) {
    final cleaned = ZipVoiceLexiconBuilder.prepareZipVoiceText(rawText);
    if (cleaned.isEmpty) return const [];
    return LocalPdfProcessor.splitIntoTtsChunks(
      cleaned,
      maxChars: 160,
      minChars: 40,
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

void _zipVoiceWorkerEntry(SendPort mainPort) {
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

      final tokensPath = message['tokensPath'] as String;
      final encoderPath = message['encoderPath'] as String;
      final decoderPath = message['decoderPath'] as String;
      final vocoderPath = message['vocoderPath'] as String;
      final lexiconPath = message['lexiconPath'] as String;
      final numThreads = message['numThreads'] as int;
      final modelKey = '$encoderPath|$vocoderPath|$lexiconPath|$numThreads';

      if (cachedTts == null || cachedModelKey != modelKey) {
        cachedTts?.free();
        final config = sherpa_onnx.OfflineTtsConfig(
          model: sherpa_onnx.OfflineTtsModelConfig(
            zipvoice: sherpa_onnx.OfflineTtsZipVoiceModelConfig(
              tokens: tokensPath,
              encoder: encoderPath,
              decoder: decoderPath,
              vocoder: vocoderPath,
              lexicon: lexiconPath,
              featScale: 0.1,
              tShift: 0.5,
              targetRms: 0.1,
              guidanceScale: 1.0,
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
        // Keep up to 18s so the full guided script stays intact, and append
        // 150ms of trailing silence so ZipVoice never bleeds the last prompt
        // syllable into the start of generated audio.
        final prepared = WavUtils.prepareReferenceAudio(
          WavUtils.decodePcm16Wav(rawBytes),
          maxSeconds: 18.0,
        );
        final padCount = (prepared.sampleRate * 0.15).round();
        final padded = Float32List(prepared.samples.length + padCount);
        padded.setRange(0, prepared.samples.length, prepared.samples);
        cachedRefWav = DecodedWav(
          samples: padded,
          sampleRate: prepared.sampleRate,
        );
        cachedRefPath = refPath;
      }

      final refWav = cachedRefWav!;
      final rawRefText = (message['referenceText'] as String?) ?? '';
      final normalizedRefText = ZipVoiceLexiconBuilder.prepareZipVoiceText(
        rawRefText.trim().isNotEmpty ? rawRefText : kDefaultEnglishVoiceScript,
      );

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

        final utterances = LocalZipVoiceTtsService.prepareZipVoiceUtterances(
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
              numSteps: 4,
              referenceAudio: refWav.samples,
              referenceSampleRate: refWav.sampleRate,
              referenceText: normalizedRefText,
            ),
          );

          if (audio.sampleRate > 0) {
            sampleRate = audio.sampleRate;
          }
          if (audio.samples.isNotEmpty) {
            producedAny = true;
            for (var s = 0; s < audio.samples.length; s++) {
              final sample = audio.samples[s];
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
        throw StateError('ZipVoice no generó muestras de audio para este fragmento.');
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
