import 'package:material_ui/material_ui.dart';
import 'package:just_audio/just_audio.dart';

import '../../app_state.dart';
import '../../data/models/book_models.dart';

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.appState,
    required this.book,
  });

  final ReaderAppState appState;
  final BookRecord book;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  List<AudioBatchRecord> _batches = const [];
  bool _loading = true;
  String? _error;
  double _speed = 1.0;

  static const _speeds = [0.8, 1.0, 1.25, 1.5, 1.75, 2.0];

  @override
  void initState() {
    super.initState();
    _initPlayer();
  }

  Future<void> _initPlayer() async {
    try {
      final batches = await widget.appState.db.listBatchesForBook(widget.book.id);
      _batches = batches;
      if (widget.appState.playerService.currentBookId != widget.book.id) {
        await widget.appState.playerService.loadBook(widget.book, batches);
      } else {
        await widget.appState.playerService.appendNewBatches(batches);
      }
    } catch (e) {
      _error = e.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _formatDuration(Duration d) {
    final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (d.inHours > 0) {
      return '${d.inHours}:$mins:$secs';
    }
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.appState.playerService.player;

    return Scaffold(
      appBar: AppBar(title: Text(widget.book.title)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(_error!, textAlign: TextAlign.center),
              ),
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      StreamBuilder<int?>(
                        stream: player.currentIndexStream,
                        builder: (context, snapshot) {
                          final idx = snapshot.data ?? 0;
                          final playable =
                              widget.appState.playerService.loadedBatches;
                          final current = (idx >= 0 && idx < playable.length)
                              ? playable[idx]
                              : null;
                          return Column(
                            children: [
                              Text(
                                current?.chapterTitle ?? widget.book.title,
                                style: Theme.of(context).textTheme.titleMedium,
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Lote ${idx + 1} de ${playable.length} disponibles',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: 16),
                      StreamBuilder<Duration>(
                        stream: player.positionStream,
                        builder: (context, posSnap) {
                          final pos = posSnap.data ?? Duration.zero;
                          final total = player.duration ?? Duration.zero;
                          final maxMs = total.inMilliseconds > 0
                              ? total.inMilliseconds.toDouble()
                              : 1.0;
                          final currentMs =
                              pos.inMilliseconds.clamp(0, maxMs.toInt()).toDouble();
                          return Column(
                            children: [
                              Slider(
                                value: currentMs,
                                max: maxMs,
                                onChanged: (v) => player.seek(
                                  Duration(milliseconds: v.round()),
                                ),
                              ),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(_formatDuration(pos)),
                                  Text(_formatDuration(total)),
                                ],
                              ),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton.filledTonal(
                            iconSize: 28,
                            onPressed: () => widget.appState.playerService
                                .skipBy(const Duration(seconds: -15)),
                            icon: const Icon(Icons.replay_10),
                            tooltip: '-15s',
                          ),
                          const SizedBox(width: 20),
                          StreamBuilder<PlayerState>(
                            stream: player.playerStateStream,
                            builder: (context, snap) {
                              final playing = snap.data?.playing ?? false;
                              return IconButton.filled(
                                iconSize: 42,
                                onPressed: () =>
                                    widget.appState.playerService.togglePlayPause(),
                                icon: Icon(
                                  playing ? Icons.pause : Icons.play_arrow,
                                ),
                              );
                            },
                          ),
                          const SizedBox(width: 20),
                          IconButton.filledTonal(
                            iconSize: 28,
                            onPressed: () => widget.appState.playerService
                                .skipBy(const Duration(seconds: 15)),
                            icon: const Icon(Icons.forward_10),
                            tooltip: '+15s',
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 8,
                        children: _speeds.map((s) {
                          return ChoiceChip(
                            label: Text('${s}x'),
                            selected: _speed == s,
                            onSelected: (_) {
                              setState(() => _speed = s);
                              widget.appState.playerService.setSpeed(s);
                            },
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: _batches.length,
                    itemBuilder: (context, idx) {
                      final batch = _batches[idx];
                      return ListTile(
                        leading: Icon(
                          batch.isDone
                              ? Icons.audiotrack
                              : Icons.hourglass_bottom,
                        ),
                        title: Text(batch.chapterTitle),
                        subtitle: Text(
                          batch.previewText.isNotEmpty
                              ? batch.previewText
                              : 'Lote ${batch.batchIndex + 1}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: batch.isDone
                            ? Text('${batch.durationSec.round()}s')
                            : const Text('Pendiente'),
                        enabled: batch.isDone,
                        onTap: batch.isDone
                            ? () {
                                final playableIdx = widget
                                    .appState
                                    .playerService
                                    .loadedBatches
                                    .indexWhere(
                                      (b) => b.batchIndex == batch.batchIndex,
                                    );
                                if (playableIdx >= 0) {
                                  widget.appState.playerService
                                      .seekToBatch(playableIdx);
                                }
                              }
                            : null,
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
