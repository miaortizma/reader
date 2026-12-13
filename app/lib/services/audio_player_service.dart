import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';

import '../data/db/reader_database.dart';
import '../data/models/book_models.dart';

/// Offline audiobook player built on `just_audio` (`setAudioSources` / `addAudioSource`)
/// and `audio_session` for proper Android audio focus and checkpoint persistence.
class AudioPlayerService {
  AudioPlayerService({required this._db, AudioPlayer? player})
    : _player = player ?? AudioPlayer();

  final ReaderDatabase _db;
  final AudioPlayer _player;

  String? _currentBookId;
  List<AudioBatchRecord> _loadedBatches = const [];
  StreamSubscription<Duration>? _positionSub;
  DateTime _lastSavedAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _sessionConfigured = false;

  AudioPlayer get player => _player;
  String? get currentBookId => _currentBookId;
  List<AudioBatchRecord> get loadedBatches => _loadedBatches;

  Future<void> _configureAudioSession() async {
    if (_sessionConfigured) return;
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.speech());
      session.becomingNoisyEventStream.listen((_) {
        _player.pause();
      });
      _sessionConfigured = true;
    } catch (_) {
      // Safe fallback in unit tests or desktop hosts without Android audio session.
    }
  }

  /// Loads all currently downloaded batches of [book] into `just_audio` using the
  /// non-deprecated `setAudioSources` API and seeks to the last saved checkpoint.
  Future<void> loadBook(BookRecord book, List<AudioBatchRecord> batches) async {
    await _configureAudioSession();
    final playable = batches.where((b) => b.isDone).toList();
    if (playable.isEmpty) {
      throw StateError('Este libro aún no tiene lotes de audio descargados.');
    }

    _currentBookId = book.id;
    _loadedBatches = playable;

    final sources = playable
        .map((b) => AudioSource.file(b.localAudioPath!, tag: b))
        .toList();

    final safeIndex = book.lastBatchIndex.clamp(0, playable.length - 1);
    final initialPos = Duration(milliseconds: book.lastPositionMs);

    await _player.setAudioSources(
      sources,
      initialIndex: safeIndex,
      initialPosition: initialPos,
    );

    await _positionSub?.cancel();
    _positionSub = _player.positionStream.listen((pos) {
      final now = DateTime.now();
      if (now.difference(_lastSavedAt) >= const Duration(seconds: 4)) {
        _lastSavedAt = now;
        _persistCheckpoint(pos);
      }
    });
  }

  /// Dynamically appends newly downloaded batches while the user is already listening.
  Future<void> appendNewBatches(List<AudioBatchRecord> allBatches) async {
    final playable = allBatches.where((b) => b.isDone).toList();
    if (playable.length <= _loadedBatches.length) return;
    final newOnes = playable.sublist(_loadedBatches.length);
    for (final batch in newOnes) {
      await _player.addAudioSource(
        AudioSource.file(batch.localAudioPath!, tag: batch),
      );
    }
    _loadedBatches = playable;
  }

  Future<void> togglePlayPause() async {
    if (_player.playing) {
      await _player.pause();
      await _persistCheckpoint(_player.position);
    } else {
      await _player.play();
    }
  }

  Future<void> skipBy(Duration delta) async {
    final target = _player.position + delta;
    final maxDur = _player.duration ?? Duration.zero;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (maxDur > Duration.zero && target > maxDur ? maxDur : target);
    await _player.seek(clamped);
    await _persistCheckpoint(clamped);
  }

  Future<void> seekToBatch(int index) async {
    if (index < 0 || index >= _loadedBatches.length) return;
    await _player.seek(Duration.zero, index: index);
    await _persistCheckpoint(Duration.zero, forcedIndex: index);
  }

  Future<void> setSpeed(double speed) async {
    await _player.setSpeed(speed.clamp(0.75, 2.5));
  }

  Future<void> _persistCheckpoint(Duration pos, {int? forcedIndex}) async {
    final bookId = _currentBookId;
    if (bookId == null) return;
    final idx = forcedIndex ?? _player.currentIndex ?? 0;
    await _db.updatePlaybackPosition(
      bookId,
      batchIndex: idx,
      positionMs: pos.inMilliseconds,
    );
  }

  Future<void> dispose() async {
    await _positionSub?.cancel();
    await _player.dispose();
  }
}
