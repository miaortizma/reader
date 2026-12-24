import 'package:flutter/services.dart';

class RecordedVoiceClip {
  const RecordedVoiceClip({
    required this.path,
    required this.durationSec,
    required this.sampleRate,
  });

  final String path;
  final double durationSec;
  final int sampleRate;
}

/// Platform-agnostic interface for recording private local WAV voice prompts.
abstract class VoiceRecorder {
  Future<void> startRecording(String outputWavPath, {int sampleRate = 24000});
  Future<RecordedVoiceClip?> stopRecording();
}

/// Android `AudioRecord` implementation via `MethodChannel` (writes 24kHz mono
/// 16-bit PCM WAV directly to local app storage with zero cloud upload).
class NativeVoiceRecorder implements VoiceRecorder {
  static const _channel = MethodChannel('com.miaortizma.reader/voice_recorder');

  @override
  Future<void> startRecording(
    String outputWavPath, {
    int sampleRate = 24000,
  }) async {
    await _channel.invokeMethod<bool>('startRecording', {
      'path': outputWavPath,
      'sampleRate': sampleRate,
    });
  }

  @override
  Future<RecordedVoiceClip?> stopRecording() async {
    final res = await _channel.invokeMapMethod<String, dynamic>('stopRecording');
    if (res == null) return null;
    final path = res['path'] as String?;
    if (path == null || path.isEmpty) return null;
    return RecordedVoiceClip(
      path: path,
      durationSec: ((res['durationSec'] as num?) ?? 0).toDouble(),
      sampleRate: (res['sampleRate'] as int?) ?? 24000,
    );
  }
}
