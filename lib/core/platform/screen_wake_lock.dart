/// Battuta — keeps the screen on while the stage view is open.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Keeps the device screen from sleeping while anyone holds it: the screen
/// may turn off once every holder has released. Implementations never throw.
abstract interface class ScreenWakeLock {
  /// Prevents the screen from turning off until [holder] calls [disable].
  Future<void> enable(Object holder);

  /// Releases [holder]'s claim; harmless when it has none.
  Future<void> disable(Object holder);
}

/// [ScreenWakeLock] backed by the `wakelock_plus` plugin. Platforms where the
/// plugin is missing or fails are ignored (logged in debug builds).
class PluginScreenWakeLock implements ScreenWakeLock {
  /// [toggle] replaces the plugin call in tests.
  PluginScreenWakeLock({Future<void> Function({required bool enable})? toggle})
    : _toggle = toggle ?? WakelockPlus.toggle;

  final Future<void> Function({required bool enable}) _toggle;
  final Set<Object> _holders = {};

  // Plugin calls run one after the other, and each reads the holders when it
  // runs, so the last one always leaves the screen as it should be.
  Future<void> _calls = Future<void>.value();

  @override
  Future<void> enable(Object holder) {
    _holders.add(holder);
    return _apply();
  }

  @override
  Future<void> disable(Object holder) {
    _holders.remove(holder);
    return _apply();
  }

  Future<void> _apply() => _calls = _calls.then((_) async {
    try {
      await _toggle(enable: _holders.isNotEmpty);
    } catch (error) {
      debugPrint('Screen wake lock unavailable: $error');
    }
  });
}

/// The one wake lock the Live pages share.
final screenWakeLockProvider = Provider<ScreenWakeLock>(
  (ref) => PluginScreenWakeLock(),
);
