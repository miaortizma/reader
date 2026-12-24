import 'package:wakelock_plus/wakelock_plus.dart';

/// Reference-counted coordinator around `WakelockPlus` so multiple subsystems
/// (active `PlayerScreen` reading AND background `ConversionService` synthesis)
/// never accidentally disable each other's screen-awake lock.
class WakelockCoordinator {
  WakelockCoordinator._();

  static final Set<String> _holders = <String>{};
  static Future<void> Function(bool enabled) _driver = (enabled) async {
    if (enabled) {
      await WakelockPlus.enable();
    } else {
      await WakelockPlus.disable();
    }
  };

  /// Test-only hook to intercept enable/disable transitions without platform channels.
  static void setDriverForTest(Future<void> Function(bool enabled) driver) {
    _holders.clear();
    _driver = driver;
  }

  static bool get isActive => _holders.isNotEmpty;

  static Future<void> acquire(String holder) async {
    final wasEmpty = _holders.isEmpty;
    _holders.add(holder);
    if (wasEmpty) {
      try {
        await _driver(true);
      } catch (_) {}
    }
  }

  static Future<void> release(String holder) async {
    if (!_holders.remove(holder)) return;
    if (_holders.isEmpty) {
      try {
        await _driver(false);
      } catch (_) {}
    }
  }
}
