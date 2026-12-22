import 'package:battuta/core/platform/screen_wake_lock.dart';

import 'memory_storage.dart';

/// [MemoryStorage] whose reads wait [readDelay] (a slow keychain) or throw
/// when [failReads] is set.
class SlowMemoryStorage extends MemoryStorage {
  SlowMemoryStorage({
    Map<String, String>? initial,
    this.readDelay = Duration.zero,
    this.failReads = false,
  }) : super(initial);

  final Duration readDelay;
  final bool failReads;

  @override
  Future<String?> read(String key) async {
    if (readDelay > Duration.zero) await Future<void>.delayed(readDelay);
    if (failReads) throw StateError('storage unavailable');
    return super.read(key);
  }
}

/// Records wake lock calls; [held] while anything holds the lock.
class FakeScreenWakeLock implements ScreenWakeLock {
  final List<String> calls = [];
  final Set<Object> _holders = {};

  bool get held => _holders.isNotEmpty;

  @override
  Future<void> enable(Object holder) async {
    calls.add('enable');
    _holders.add(holder);
  }

  @override
  Future<void> disable(Object holder) async {
    calls.add('disable');
    _holders.remove(holder);
  }
}
