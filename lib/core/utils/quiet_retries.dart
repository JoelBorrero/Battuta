/// Battuta — when to try again, unasked, after a connection failed.
///
/// Tries come in series. An event from outside (a sign-in, a tap, a
/// reconnection) starts one; after it, a lost connection is tried again after
/// 1, 2 and 4 s, and a timeout once, 30 s later. **Every series ends.**
library;

import 'dart:async';

/// Why a try reached no server.
enum ConnectionLoss {
  /// It failed at once.
  lost,

  /// It hung until a time limit.
  timedOut,
}

class QuietRetries {
  QuietRetries(this._retry);

  static const quickDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
  ];
  static const lateDelay = Duration(seconds: 30);

  /// Runs the next try of a series.
  final void Function(int series) _retry;

  int _series = 0;
  int _quick = 0;
  bool _lateUsed = false;
  Timer? _timer;
  bool _held = false;
  bool _paused = false;

  /// The number of the series whose tries count now.
  int get series => _series;

  /// Starts a new series, dropping a waiting or held try of the old one.
  int start() {
    _drop();
    _quick = 0;
    _lateUsed = false;
    return ++_series;
  }

  /// Ends the series: nothing waits, and a try still running schedules nothing.
  void cancel() {
    _drop();
    _series++;
  }

  /// A try of [series] ended; [loss] is `null` when it reached the server, or
  /// failed for another reason.
  void ended(int series, ConnectionLoss? loss) {
    if (series != _series) return;
    final Duration delay;
    if (_lateUsed || loss == null) {
      return cancel();
    } else if (loss == ConnectionLoss.timedOut) {
      _lateUsed = true;
      delay = lateDelay;
    } else if (_quick < quickDelays.length) {
      delay = quickDelays[_quick++];
    } else {
      return cancel();
    }
    _drop();
    if (_paused) {
      _held = true;
    } else {
      _timer = Timer(delay, () {
        _timer = null;
        _retry(_series);
      });
    }
  }

  /// The app went to the background: no try starts until [release].
  void hold() {
    _paused = true;
    if (_timer == null) return;
    _drop();
    _held = true;
  }

  /// Back in front: a held try runs at once.
  void release() {
    _paused = false;
    if (!_held) return;
    _held = false;
    _retry(_series);
  }

  void _drop() {
    _timer?.cancel();
    _timer = null;
    _held = false;
  }
}
