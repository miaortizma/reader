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
  List<AudioBatchRecord> _loadedBatches = [];
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<int?>? _indexSub;
  DateTime _lastSavedAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _pausedAt;
  bool _sessionConfigured = false;
  Future<void> _opChain = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _opChain = _opChain.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  AudioPlayer get player => _player;
  String? get currentBookId => _currentBookId;
  List<AudioBatchRecord> get loadedBatches => List.unmodifiable(_loadedBatches);

  /// Clears player state when a book's audio is reset or deleted.
  Future<void> clearIfBook(String bookId) => _serialized(() async {
    if (_currentBookId != bookId) return;
    await _positionSub?.cancel();
    _positionSub = null;
    await _indexSub?.cancel();
    _indexSub = null;
    try {
      await _player.stop();
      await _player.clearAudioSources();
    } catch (_) {}
    _currentBookId = null;
    _loadedBatches = [];
  });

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
  Future<void> loadBook(BookRecord book, List<AudioBatchRecord> batches) =>
      _serialized(() async {
    await _configureAudioSession();
    final playable = batches.where((b) => b.isDone).toList();
    if (playable.isEmpty) {
      throw StateError('Este libro aún no tiene lotes de audio descargados.');
    }

    final sortedPlayable = List<AudioBatchRecord>.of(playable)
      ..sort((a, b) => a.batchIndex.compareTo(b.batchIndex));

    final sources = sortedPlayable
        .map((b) => AudioSource.file(b.localAudioPath!, tag: b))
        .toList();

    final savedIdx = sortedPlayable.indexWhere(
      (b) => b.batchIndex == book.lastBatchIndex,
    );
    final safeIndex = savedIdx >= 0
        ? savedIdx
        : book.lastBatchIndex.clamp(0, sortedPlayable.length - 1);
    final initialPos = Duration(milliseconds: book.lastPositionMs);

    await _player.setAudioSources(
      sources,
      initialIndex: safeIndex,
      initialPosition: initialPos,
    );

    _currentBookId = book.id;
    _loadedBatches = sortedPlayable;

    await _positionSub?.cancel();
    _positionSub = _player.positionStream.listen((pos) {
      final now = DateTime.now();
      if (now.difference(_lastSavedAt) >= const Duration(seconds: 3)) {
        _lastSavedAt = now;
        _persistCheckpoint(pos);
      }
    });

    await _indexSub?.cancel();
    _indexSub = _player.currentIndexStream.listen((playlistIdx) {
      if (playlistIdx == null) return;
      _lastSavedAt = DateTime.now();
      _persistCheckpoint(_player.position, forcedIndex: playlistIdx);
    });
  });

  /// Immediately persists the current playback batch & millisecond position.
  Future<void> saveCheckpointNow() async {
    if (_currentBookId == null || _loadedBatches.isEmpty) return;
    _lastSavedAt = DateTime.now();
    await _persistCheckpoint(_player.position);
  }

  /// Computes the sorted insertion plan when newly completed batches arrive
  /// out of order (e.g. jumping to section 50, then jumping back to section 10).
  static List<(int insertAt, AudioBatchRecord batch)> computeInsertions(
    List<AudioBatchRecord> currentLoaded,
    List<AudioBatchRecord> incomingPlayable,
  ) {
    final working = List<AudioBatchRecord>.of(currentLoaded);
    final loadedIds = working.map((b) => b.batchIndex).toSet();
    final sortedIncoming = List<AudioBatchRecord>.of(incomingPlayable)
      ..sort((a, b) => a.batchIndex.compareTo(b.batchIndex));

    final plan = <(int, AudioBatchRecord)>[];
    for (final batch in sortedIncoming) {
      if (loadedIds.contains(batch.batchIndex)) continue;
      var insertAt = working.indexWhere((b) => b.batchIndex > batch.batchIndex);
      if (insertAt < 0) insertAt = working.length;
      working.insert(insertAt, batch);
      loadedIds.add(batch.batchIndex);
      plan.add((insertAt, batch));
    }
    return plan;
  }

  /// Dynamically inserts newly completed batches at their exact sorted position
  /// in `just_audio` so audio files and `batchIndex` ALWAYS stay 1:1 aligned.
  Future<void> appendNewBatches(List<AudioBatchRecord> allBatches) =>
      _serialized(() async {
    final playable = allBatches.where((b) => b.isDone).toList()
      ..sort((a, b) => a.batchIndex.compareTo(b.batchIndex));
    if (playable.isEmpty) return;

    // If previously loaded batches were removed or replaced (e.g. after reset),
    // reload the playlist cleanly.
    final incomingById = {for (final b in playable) b.batchIndex: b};
    final invalidated = _loadedBatches.any(
      (b) =>
          !incomingById.containsKey(b.batchIndex) ||
          incomingById[b.batchIndex]!.localAudioPath != b.localAudioPath,
    );
    if (invalidated) {
      // Preserve the currently playing batchIndex if it still exists in the
      // reloaded playlist so single-chapter reprocessing never unexpectedly
      // jumps the listener back to batch 0.
      final prevPlaylistIdx = _player.currentIndex;
      final prevBatchId = (prevPlaylistIdx != null &&
              prevPlaylistIdx >= 0 &&
              prevPlaylistIdx < _loadedBatches.length)
          ? _loadedBatches[prevPlaylistIdx].batchIndex
          : null;
      final preservedIdx = prevBatchId == null
          ? -1
          : playable.indexWhere((b) => b.batchIndex == prevBatchId);

      // Pause before reloading an invalidated playlist so ExoPlayer never
      // resumes playback unexpectedly on a replaced source.
      try {
        await _player.pause();
      } catch (_) {}
      final sources = playable
          .map((b) => AudioSource.file(b.localAudioPath!, tag: b))
          .toList();
      await _player.setAudioSources(
        sources,
        initialIndex: preservedIdx >= 0 ? preservedIdx : 0,
      );
      _loadedBatches = playable;
      return;
    }

    final plan = computeInsertions(_loadedBatches, playable);
    for (final (insertAt, batch) in plan) {
      final source = AudioSource.file(batch.localAudioPath!, tag: batch);
      if (insertAt >= _loadedBatches.length) {
        await _player.addAudioSource(source);
      } else {
        await _player.insertAudioSource(insertAt, source);
      }
      _loadedBatches.insert(insertAt, batch);
    }
  });

  Future<void> togglePlayPause() async {
    if (_player.playing) {
      _pausedAt = DateTime.now();
      await _player.pause();
      await _persistCheckpoint(_player.position);
    } else {
      // Smart resume rewind: if paused for > 5 minutes, step back 2 seconds so
      // the listener immediately regains sentence context (crossing batches if needed).
      if (_pausedAt != null &&
          DateTime.now().difference(_pausedAt!) >= const Duration(minutes: 5)) {
        await skipBy(const Duration(seconds: -2));
      }
      _pausedAt = null;
      await _player.play();
    }
  }

  /// Pure helper that computes the target `(playlistIndex, position)` when
  /// skipping forward or backward by [delta] across multiple loaded batches.
  static ({int index, Duration position}) computeSkipTarget({
    required int currentIndex,
    required Duration currentPosition,
    required Duration? currentDuration,
    required List<AudioBatchRecord> loadedBatches,
    required Duration delta,
  }) {
    if (loadedBatches.isEmpty) {
      final fallback = currentPosition + delta;
      return (
        index: 0,
        position: fallback < Duration.zero ? Duration.zero : fallback,
      );
    }

    Duration batchDurationMs(int idx) {
      if (idx == currentIndex &&
          currentDuration != null &&
          currentDuration > Duration.zero) {
        return currentDuration;
      }
      final sec = loadedBatches[idx].durationSec;
      return Duration(milliseconds: (sec * 1000).round().clamp(100, 3600000));
    }

    var idx = currentIndex.clamp(0, loadedBatches.length - 1);
    var posMs = currentPosition.inMilliseconds;
    var remainingMs = delta.inMilliseconds;

    if (remainingMs >= 0) {
      while (remainingMs > 0) {
        final durMs = batchDurationMs(idx).inMilliseconds;
        final room = (durMs - posMs).clamp(0, durMs);
        if (remainingMs <= room || idx >= loadedBatches.length - 1) {
          posMs = (posMs + remainingMs).clamp(0, durMs);
          break;
        }
        remainingMs -= room;
        idx++;
        posMs = 0;
      }
    } else {
      var backMs = -remainingMs;
      while (backMs > 0) {
        if (backMs <= posMs || idx <= 0) {
          posMs = (posMs - backMs).clamp(0, posMs);
          break;
        }
        backMs -= posMs;
        idx--;
        posMs = batchDurationMs(idx).inMilliseconds;
      }
    }

    return (index: idx, position: Duration(milliseconds: posMs));
  }

  Future<void> skipBy(Duration delta) => _serialized(() async {
    if (_loadedBatches.isEmpty) {
      final target = _player.position + delta;
      final clamped = target < Duration.zero ? Duration.zero : target;
      await _player.seek(clamped);
      await _persistCheckpoint(clamped);
      return;
    }

    final currentIdx = (_player.currentIndex ?? 0).clamp(
      0,
      _loadedBatches.length - 1,
    );
    final target = computeSkipTarget(
      currentIndex: currentIdx,
      currentPosition: _player.position,
      currentDuration: _player.duration,
      loadedBatches: _loadedBatches,
      delta: delta,
    );

    if (target.index != currentIdx) {
      await _player.seek(target.position, index: target.index);
      await _persistCheckpoint(target.position, forcedIndex: target.index);
    } else {
      await _player.seek(target.position);
      await _persistCheckpoint(target.position, forcedIndex: currentIdx);
    }
  });

  Future<void> seekToBatch(
    int index, {
    Duration position = Duration.zero,
  }) => _serialized(() async {
    if (index < 0 || index >= _loadedBatches.length) return;
    await _player.seek(position, index: index);
    await _persistCheckpoint(position, forcedIndex: index);
  });

  Future<void> setSpeed(double speed) async {
    await _player.setSpeed(speed.clamp(0.75, 2.5));
  }

  Future<void> _persistCheckpoint(Duration pos, {int? forcedIndex}) async {
    final bookId = _currentBookId;
    if (bookId == null) return;
    final playlistIdx = forcedIndex ?? _player.currentIndex ?? 0;
    final actualBatchIndex =
        (playlistIdx >= 0 && playlistIdx < _loadedBatches.length)
            ? _loadedBatches[playlistIdx].batchIndex
            : playlistIdx;
    await _db.updatePlaybackPosition(
      bookId,
      batchIndex: actualBatchIndex,
      positionMs: pos.inMilliseconds,
    );
  }

  Future<void> dispose() async {
    await saveCheckpointNow();
    await _positionSub?.cancel();
    await _indexSub?.cancel();
    await _player.dispose();
  }
}
