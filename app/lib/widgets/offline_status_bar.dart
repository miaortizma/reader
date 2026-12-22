import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/system/device_resource_monitor.dart';
import '../data/models/book_models.dart';

/// Compact top status strip showing Offline / Colab mode and (optionally)
/// live device CPU & RAM usage. Tapping when the offline voice pack is missing
/// triggers [onPendingModelTap] so the user can download it immediately.
class OfflineStatusBar extends StatefulWidget {
  const OfflineStatusBar({
    super.key,
    required this.appState,
    this.onPendingModelTap,
  });

  final ReaderAppState appState;
  final VoidCallback? onPendingModelTap;

  @override
  State<OfflineStatusBar> createState() => _OfflineStatusBarState();
}

class _OfflineStatusBarState extends State<OfflineStatusBar> {
  final _monitor = DeviceResourceMonitor();

  @override
  void initState() {
    super.initState();
    _syncMonitorState();
    widget.appState.addListener(_syncMonitorState);
  }

  void _syncMonitorState() {
    if (widget.appState.showResourceMonitor) {
      _monitor.start();
    } else {
      _monitor.stop();
    }
  }

  @override
  void dispose() {
    widget.appState.removeListener(_syncMonitorState);
    _monitor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.appState,
      builder: (context, _) {
        final appState = widget.appState;
        final isRunning = appState.conversionService.isRunning;
        final activeBookId = appState.conversionService.activeBookId;

        bool isColabActive = false;
        if (isRunning && activeBookId != null) {
          for (final b in appState.books) {
            if (b.id == activeBookId) {
              isColabActive = !TtsEngineOption.fromId(b.ttsEngine).isLocal;
              break;
            }
          }
        }

        final isOfflineMode = !isColabActive;
        final colorScheme = Theme.of(context).colorScheme;
        final bgColor = isOfflineMode
            ? (isRunning
                ? colorScheme.primaryContainer
                : colorScheme.surfaceContainerHighest)
            : colorScheme.tertiaryContainer;
        final fgColor = isOfflineMode
            ? (isRunning
                ? colorScheme.onPrimaryContainer
                : colorScheme.onSurfaceVariant)
            : colorScheme.onTertiaryContainer;

        final modelMissing =
            !appState.localKokoroReady && !appState.isDownloadingLocalModel;

        String modeLabel;
        if (appState.isDownloadingLocalModel) {
          final pct = appState.localModelProgress != null
              ? ' ${(appState.localModelProgress! * 100).round()}%'
              : '';
          modeLabel = 'OFFLINE • Descargando voz$pct';
        } else if (isColabActive) {
          modeLabel = 'COLAB GPU • Activo';
        } else if (isRunning) {
          modeLabel = 'OFFLINE • Generando audio';
        } else if (appState.localKokoroReady) {
          modeLabel = 'MODO OFFLINE';
        } else {
          modeLabel = 'OFFLINE • Toca para descargar voz';
        }

        return Material(
          color: bgColor,
          child: InkWell(
            onTap: modelMissing ? widget.onPendingModelTap : null,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: StreamBuilder<ResourceSnapshot>(
                  stream: _monitor.stream,
                  initialData: _monitor.latest,
                  builder: (context, snap) {
                    final showMetrics = appState.showResourceMonitor;
                    final metrics = snap.data ?? _monitor.latest;
                    final cpuText = showMetrics && metrics.cpuPercent != null
                        ? 'CPU ${metrics.cpuPercent!.round()}%'
                        : null;
                    final ramText = showMetrics && metrics.ramMb > 0
                        ? 'RAM ${metrics.ramMb} MB'
                        : null;

                    return Row(
                      children: [
                        Icon(
                          isColabActive
                              ? Icons.cloud_done_outlined
                              : isRunning
                              ? Icons.graphic_eq
                              : modelMissing
                              ? Icons.download_for_offline_outlined
                              : Icons.offline_bolt_outlined,
                          size: 15,
                          color: fgColor,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            modeLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.2,
                              color: fgColor,
                            ),
                          ),
                        ),
                        if (cpuText != null) ...[
                          _MetricPill(
                            label: cpuText,
                            color: fgColor,
                            highlight: (metrics.cpuPercent ?? 0) >= 60,
                          ),
                          const SizedBox(width: 6),
                        ],
                        if (ramText != null)
                          _MetricPill(
                            label: ramText,
                            color: fgColor,
                            highlight: false,
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MetricPill extends StatelessWidget {
  const _MetricPill({
    required this.label,
    required this.color,
    required this.highlight,
  });

  final String label;
  final Color color;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: highlight ? color.withAlpha(40) : color.withAlpha(20),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}
