import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

class VoicePromptQuality {
  const VoicePromptQuality({
    required this.durationSec,
    required this.rms,
    required this.peak,
    required this.clippedRatio,
    required this.isAcceptable,
    this.issueMessage,
    this.warningMessage,
  });

  final double durationSec;
  final double rms;
  final double peak;
  final double clippedRatio;
  final bool isAcceptable;
  final String? issueMessage;
  final String? warningMessage;
}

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

  /// Studio voice-cloning reference preprocessing pipeline (runs transparently
  /// on BOTH newly recorded and previously saved WAV samples):
  /// 1. DC offset removal (centers waveform strictly at 0.0)
  /// 2. 2nd-order Butterworth 80 Hz high-pass filter (removes rumble/hum)
  /// 3. Gentle adaptive noise-floor attenuation (soft expander, max -10 dB,
  ///    zero hard-gating artifacts)
  /// 4. Leading/trailing silence trimming with 60ms padding + 15ms cosine fades
  /// 5. Safe `-3 dB` (~0.71) peak normalization for Mimi codec headroom
  static DecodedWav prepareReferenceAudio(
    DecodedWav input, {
    double silenceThreshold = 0.015,
    double maxSeconds = 10.0,
    double targetPeak = 0.71,
  }) {
    final samples = input.samples;
    final sr = input.sampleRate;
    if (samples.isEmpty || sr <= 0) return input;

    // 1) DC offset removal.
    var mean = 0.0;
    for (var i = 0; i < samples.length; i++) {
      mean += samples[i];
    }
    mean /= samples.length;
    final work = Float32List(samples.length);
    for (var i = 0; i < samples.length; i++) {
      work[i] = samples[i] - mean;
    }

    // 2) 2nd-order Butterworth high-pass filter at 80 Hz (Q = 1/sqrt(2)).
    if (sr >= 8000) {
      _applyHighPass80HzInPlace(work, sr);
    }

    // 3) Gentle adaptive noise-floor attenuation (soft downward expander).
    _applyGentleNoiseFloorReductionInPlace(work, sr);

    // 4) Trim leading/trailing silence with 60ms speech-edge padding.
    var start = 0;
    while (start < work.length && work[start].abs() < silenceThreshold) {
      start++;
    }
    var end = work.length - 1;
    while (end > start && work[end].abs() < silenceThreshold) {
      end--;
    }

    final pad = (sr * 0.06).round();
    start = (start - pad).clamp(0, work.length - 1);
    end = (end + pad).clamp(start, work.length - 1);

    final maxSamples = (sr * maxSeconds).round();
    final len = (end - start + 1).clamp(0, maxSamples);
    final trimmed = Float32List(len);

    var peak = 0.0;
    for (var i = 0; i < len; i++) {
      final v = work[start + i];
      trimmed[i] = v;
      final a = v.abs();
      if (a > peak) peak = a;
    }

    // 5) Safe -3 dB peak normalization (max 4x gain so noise isn't amplified).
    if (peak > 0.001) {
      final gain = (targetPeak / peak).clamp(0.4, 4.0);
      for (var i = 0; i < len; i++) {
        trimmed[i] = (trimmed[i] * gain).clamp(-0.98, 0.98);
      }
    }

    // 6) Smooth 15ms cosine fade-in / fade-out to prevent boundary clicks.
    final fadeSamples = math.min((sr * 0.015).round(), len ~/ 4);
    for (var i = 0; i < fadeSamples; i++) {
      final w = 0.5 * (1.0 - math.cos(math.pi * i / fadeSamples));
      trimmed[i] *= w;
      trimmed[len - 1 - i] *= w;
    }

    return DecodedWav(samples: trimmed, sampleRate: sr);
  }

  static void _applyHighPass80HzInPlace(Float32List samples, int sampleRate) {
    const cutoffHz = 80.0;
    final w0 = 2.0 * math.pi * cutoffHz / sampleRate;
    final cosW0 = math.cos(w0);
    final alpha = math.sin(w0) / (2.0 * math.sqrt1_2);

    final a0 = 1.0 + alpha;
    final b0 = ((1.0 + cosW0) * 0.5) / a0;
    final b1 = (-(1.0 + cosW0)) / a0;
    final b2 = b0;
    final a1 = (-2.0 * cosW0) / a0;
    final a2 = (1.0 - alpha) / a0;

    var z1 = 0.0;
    var z2 = 0.0;
    for (var i = 0; i < samples.length; i++) {
      final x = samples[i];
      final y = b0 * x + z1;
      z1 = b1 * x - a1 * y + z2;
      z2 = b2 * x - a2 * y;
      samples[i] = y;
    }
  }

  static void _applyGentleNoiseFloorReductionInPlace(
    Float32List samples,
    int sampleRate,
  ) {
    final frameLen = math.max(1, (sampleRate * 0.02).round()); // 20ms frames
    final numFrames = samples.length ~/ frameLen;
    if (numFrames < 8) return;

    final rmsValues = List<double>.filled(numFrames, 0.0);
    for (var f = 0; f < numFrames; f++) {
      var sumSq = 0.0;
      final base = f * frameLen;
      for (var j = 0; j < frameLen; j++) {
        final s = samples[base + j];
        sumSq += s * s;
      }
      rmsValues[f] = math.sqrt(sumSq / frameLen);
    }

    final sorted = List<double>.of(rmsValues)..sort();
    final noiseFloor = sorted[(numFrames * 0.15).floor()];
    final speechRef = sorted[(numFrames * 0.85).floor()];
    // Skip if recording is already clean (very low noise floor) or lacks speech contrast.
    if (noiseFloor < 0.002 || speechRef < noiseFloor * 2.2) return;

    final lowThresh = noiseFloor * 1.6;
    final highThresh = noiseFloor * 2.8;
    const minGain = 0.32; // Gentle ~-10 dB max attenuation (no hard gate).

    var envGain = 1.0;
    for (var f = 0; f < numFrames; f++) {
      final r = rmsValues[f];
      final double targetGain;
      if (r <= lowThresh) {
        targetGain = minGain;
      } else if (r >= highThresh) {
        targetGain = 1.0;
      } else {
        final t = (r - lowThresh) / (highThresh - lowThresh);
        targetGain = minGain + (1.0 - minGain) * t;
      }
      final base = f * frameLen;
      final end = math.min(samples.length, base + frameLen);
      for (var j = base; j < end; j++) {
        // Smooth per-sample attack/release to prevent zipper clicks.
        final coeff = targetGain > envGain ? 0.006 : 0.0015;
        envGain += (targetGain - envGain) * coeff;
        samples[j] *= envGain;
      }
    }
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

  /// Evaluates raw (pre-normalization) speech duration, loudness (RMS), and
  /// clipping so the guided recorder can guarantee a clean voice-cloning prompt.
  static VoicePromptQuality analyzeVoicePrompt(
    DecodedWav raw, {
    double minSpeechSeconds = 5.0,
  }) {
    if (raw.samples.isEmpty || raw.sampleRate <= 0) {
      return const VoicePromptQuality(
        durationSec: 0,
        rms: 0,
        peak: 0,
        clippedRatio: 0,
        isAcceptable: false,
        issueMessage: 'No se detectó audio en la grabación.',
      );
    }

    // Measure trimmed speech window BEFORE peak normalization so we catch
    // silent or whisper-quiet recordings accurately.
    final samples = raw.samples;
    var start = 0;
    while (start < samples.length && samples[start].abs() < 0.012) {
      start++;
    }
    var end = samples.length - 1;
    while (end > start && samples[end].abs() < 0.012) {
      end--;
    }

    final speechLen = end >= start ? (end - start + 1) : 0;
    final speechDur = speechLen / raw.sampleRate;

    var sumSq = 0.0;
    var peak = 0.0;
    var clipped = 0;
    for (var i = start; i <= end && i < samples.length; i++) {
      final a = samples[i].abs();
      sumSq += a * a;
      if (a > peak) peak = a;
      if (a >= 0.98) clipped++;
    }
    final rms = speechLen > 0 ? math.sqrt(sumSq / speechLen) : 0.0;
    final clippedRatio = speechLen > 0 ? clipped / speechLen : 0.0;

    if (rms < 0.012 || peak < 0.04) {
      return VoicePromptQuality(
        durationSec: speechDur,
        rms: rms,
        peak: peak,
        clippedRatio: clippedRatio,
        isAcceptable: false,
        issueMessage:
            'El volumen es muy bajo o solo hay silencio. Acércate al micrófono y lee el texto con voz normal.',
      );
    }

    if (speechDur < minSpeechSeconds) {
      return VoicePromptQuality(
        durationSec: speechDur,
        rms: rms,
        peak: peak,
        clippedRatio: clippedRatio,
        isAcceptable: false,
        issueMessage:
            'Grabación muy corta (${speechDur.toStringAsFixed(1)}s de voz). Lee el texto completo durante al menos ${minSpeechSeconds.round()} segundos para un clonado fiel.',
      );
    }

    final warning = clippedRatio > 0.03
        ? 'El audio se saturó ligeramente. Puedes guardarlo o alejarte unos centímetros y re-grabar.'
        : null;

    return VoicePromptQuality(
      durationSec: speechDur,
      rms: rms,
      peak: peak,
      clippedRatio: clippedRatio,
      isAcceptable: true,
      warningMessage: warning,
    );
  }
}
