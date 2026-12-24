import 'dart:io';
import 'dart:typed_data';

class DecodedWav {
  const DecodedWav({
    required this.samples,
    required this.sampleRate,
  });

  /// Mono normalized PCM samples in `[-1.0, 1.0]`.
  final Float32List samples;
  final int sampleRate;

  double get durationSec =>
      sampleRate > 0 ? samples.length / sampleRate : 0.0;
}

/// Pure-Dart WAV (16-bit PCM) reader, silence trimmer, peak normalizer, and
/// writer used for private on-device voice cloning prompts.
class WavUtils {
  /// Parses a RIFF/WAVE 16-bit PCM file into mono `Float32List` samples.
  static DecodedWav decodePcm16Wav(Uint8List bytes) {
    if (bytes.length < 44) {
      throw const FormatException('Archivo WAV inválido o demasiado corto.');
    }
    final data = ByteData.sublistView(bytes);
    final riff = String.fromCharCodes(bytes.sublist(0, 4));
    final wave = String.fromCharCodes(bytes.sublist(8, 12));
    if (riff != 'RIFF' || wave != 'WAVE') {
      throw const FormatException('El archivo no es un WAV PCM válido.');
    }

    var channels = 1;
    var sampleRate = 24000;
    var bitsPerSample = 16;
    var audioFormat = 1;
    var dataOffset = -1;
    var dataSize = 0;

    var offset = 12;
    while (offset + 8 <= bytes.length) {
      final chunkId = String.fromCharCodes(bytes.sublist(offset, offset + 4));
      final chunkSize = data.getUint32(offset + 4, Endian.little);
      final bodyStart = offset + 8;
      if (chunkId == 'fmt ' && bodyStart + 16 <= bytes.length) {
        audioFormat = data.getUint16(bodyStart, Endian.little);
        channels = data.getUint16(bodyStart + 2, Endian.little);
        sampleRate = data.getUint32(bodyStart + 4, Endian.little);
        bitsPerSample = data.getUint16(bodyStart + 14, Endian.little);
      } else if (chunkId == 'data') {
        dataOffset = bodyStart;
        dataSize = chunkSize.clamp(0, bytes.length - bodyStart);
        break;
      }
      offset = bodyStart + chunkSize + (chunkSize.isOdd ? 1 : 0);
    }

    if (audioFormat != 1 || bitsPerSample != 16 || dataOffset < 0) {
      throw const FormatException(
        'Solo se admiten archivos WAV PCM de 16 bits sin compresión.',
      );
    }

    final frameBytes = 2 * channels;
    final frameCount = dataSize ~/ frameBytes;
    final out = Float32List(frameCount);
    for (var i = 0; i < frameCount; i++) {
      var sum = 0.0;
      for (var ch = 0; ch < channels; ch++) {
        final sample = data.getInt16(
          dataOffset + i * frameBytes + ch * 2,
          Endian.little,
        );
        sum += sample / 32768.0;
      }
      out[i] = (sum / channels).clamp(-1.0, 1.0);
    }

    return DecodedWav(samples: out, sampleRate: sampleRate);
  }

  /// Trims leading/trailing silence and peak-normalizes the clip to `0.92`
  /// (capped at [maxSeconds]) so Pocket TTS extracts a clean speaker embedding.
  static DecodedWav prepareReferenceAudio(
    DecodedWav input, {
    double silenceThreshold = 0.015,
    double maxSeconds = 15.0,
  }) {
    final samples = input.samples;
    if (samples.isEmpty || input.sampleRate <= 0) return input;

    var start = 0;
    while (start < samples.length && samples[start].abs() < silenceThreshold) {
      start++;
    }
    var end = samples.length - 1;
    while (end > start && samples[end].abs() < silenceThreshold) {
      end--;
    }

    // Keep 60ms padding around speech edges.
    final pad = (input.sampleRate * 0.06).round();
    start = (start - pad).clamp(0, samples.length - 1);
    end = (end + pad).clamp(start, samples.length - 1);

    final maxSamples = (input.sampleRate * maxSeconds).round();
    final len = (end - start + 1).clamp(0, maxSamples);
    final trimmed = Float32List(len);

    var peak = 0.0;
    for (var i = 0; i < len; i++) {
      final v = samples[start + i];
      trimmed[i] = v;
      final a = v.abs();
      if (a > peak) peak = a;
    }

    if (peak > 0.001) {
      final gain = (0.92 / peak).clamp(0.5, 4.0);
      for (var i = 0; i < len; i++) {
        trimmed[i] = (trimmed[i] * gain).clamp(-1.0, 1.0);
      }
    }

    return DecodedWav(samples: trimmed, sampleRate: input.sampleRate);
  }

  /// Encodes mono `Float32List` samples in `[-1, 1]` to a standard 16-bit PCM WAV.
  static Uint8List encodePcm16Wav(Float32List samples, int sampleRate) {
    final dataSize = samples.length * 2;
    final out = Uint8List(44 + dataSize);
    final bd = ByteData.sublistView(out);
    out.setRange(0, 4, 'RIFF'.codeUnits);
    bd.setUint32(4, 36 + dataSize, Endian.little);
    out.setRange(8, 12, 'WAVE'.codeUnits);
    out.setRange(12, 16, 'fmt '.codeUnits);
    bd.setUint32(16, 16, Endian.little);
    bd.setUint16(20, 1, Endian.little);
    bd.setUint16(22, 1, Endian.little);
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, sampleRate * 2, Endian.little);
    bd.setUint16(32, 2, Endian.little);
    bd.setUint16(34, 16, Endian.little);
    out.setRange(36, 40, 'data'.codeUnits);
    bd.setUint32(40, dataSize, Endian.little);

    for (var i = 0; i < samples.length; i++) {
      final v = (samples[i].clamp(-1.0, 1.0) * 32767.0).round();
      bd.setInt16(44 + i * 2, v, Endian.little);
    }
    return out;
  }

  static Future<DecodedWav> readAndPrepareFile(String wavPath) async {
    final bytes = await File(wavPath).readAsBytes();
    final decoded = decodePcm16Wav(bytes);
    return prepareReferenceAudio(decoded);
  }
}
