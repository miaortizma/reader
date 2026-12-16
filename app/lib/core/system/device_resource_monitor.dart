import 'dart:async';
import 'dart:io';

class ResourceSnapshot {
  const ResourceSnapshot({
    required this.ramMb,
    this.cpuPercent,
  });

  /// Resident Set Size (RSS) of the Reader process in megabytes.
  final int ramMb;

  /// App CPU utilization across device cores (0-100%), or null if unavailable.
  final double? cpuPercent;
}

/// Lightweight, permission-free Android/Linux resource monitor that reads
/// `ProcessInfo.currentRss` (RAM) and `/proc/self/stat` (app CPU ticks across
/// all Dart isolates and native ONNX Runtime threads).
class DeviceResourceMonitor {
  DeviceResourceMonitor({
    this.interval = const Duration(seconds: 2),
    this.clockTicksPerSec = 100,
  });

  final Duration interval;
  final int clockTicksPerSec;

  Timer? _timer;
  int? _lastProcTicks;
  DateTime? _lastSampleTime;

  final _controller = StreamController<ResourceSnapshot>.broadcast();
  Stream<ResourceSnapshot> get stream => _controller.stream;

  ResourceSnapshot _latest = ResourceSnapshot(
    ramMb: _currentRssMb(),
  );
  ResourceSnapshot get latest => _latest;

  void start() {
    if (_timer != null) return;
    _sample();
    _timer = Timer.periodic(interval, (_) => _sample());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    stop();
    _controller.close();
  }

  void _sample() {
    final now = DateTime.now();
    final ramMb = _currentRssMb();
    double? cpuPct;

    if (Platform.isAndroid || Platform.isLinux) {
      try {
        final statContent = File('/proc/self/stat').readAsStringSync();
        final ticks = parseProcSelfStatTicks(statContent);
        if (ticks != null && _lastProcTicks != null && _lastSampleTime != null) {
          final elapsedSec =
              now.difference(_lastSampleTime!).inMicroseconds / 1e6;
          if (elapsedSec > 0.1) {
            final deltaTicks = (ticks - _lastProcTicks!).clamp(0, 1 << 30);
            final cpuSec = deltaTicks / clockTicksPerSec;
            final cores = Platform.numberOfProcessors.clamp(1, 32);
            cpuPct = ((cpuSec / (elapsedSec * cores)) * 100.0).clamp(0.0, 100.0);
          }
        }
        _lastProcTicks = ticks;
        _lastSampleTime = now;
      } catch (_) {
        // Ignore if /proc/self/stat is restricted.
      }
    }

    _latest = ResourceSnapshot(ramMb: ramMb, cpuPercent: cpuPct);
    if (!_controller.isClosed) {
      _controller.add(_latest);
    }
  }

  static int _currentRssMb() {
    try {
      return (ProcessInfo.currentRss / (1024 * 1024)).round();
    } catch (_) {
      return 0;
    }
  }

  /// Parses `utime + stime` (fields 14 and 15) from a Linux `/proc/self/stat` line.
  static int? parseProcSelfStatTicks(String statLine) {
    // Field 2 is `(comm)` which may contain spaces/parens; split after last `)`.
    final closeParen = statLine.lastIndexOf(')');
    if (closeParen < 0 || closeParen + 2 >= statLine.length) return null;
    final rest = statLine.substring(closeParen + 2).trim().split(RegExp(r'\s+'));
    // After `(comm)`, index 0 is field 3 (state), so field 14 (utime) is index 11
    // and field 15 (stime) is index 12.
    if (rest.length <= 12) return null;
    final utime = int.tryParse(rest[11]);
    final stime = int.tryParse(rest[12]);
    if (utime == null || stime == null) return null;
    return utime + stime;
  }
}
