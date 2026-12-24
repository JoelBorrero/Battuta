/// When a try that reached no server is repeated, and that every series ends.
library;

import 'package:battuta/core/utils/quiet_retries.dart';
import 'package:flutter_test/flutter_test.dart';

const _s = Duration(seconds: 1);
const _ms = Duration(milliseconds: 1);
const _lost = ConnectionLoss.lost;
const _timedOut = ConnectionLoss.timedOut;

void main() {
  /// Retries whose tries end as [losses] say, one after the other (then
  /// reached), with the moment of each.
  QuietRetries retries(List<ConnectionLoss?> losses, List<int> tries) {
    late final QuietRetries retries;
    return retries = QuietRetries((series) {
      tries.add(series);
      retries.ended(
        series,
        tries.length <= losses.length ? losses[tries.length - 1] : null,
      );
    });
  }

  testWidgets('always lost: again after 1, 2 and 4 s, then no more', (
    tester,
  ) async {
    final tries = <int>[];
    final r = retries(List.filled(10, _lost), tries);
    r.ended(r.start(), _lost);
    for (final (wait, count) in [(1, 1), (2, 2), (4, 3)]) {
      await tester.pump(_s * wait - _ms);
      expect(tries, hasLength(count - 1));
      await tester.pump(_ms);
      expect(tries, hasLength(count));
    }
    await tester.pump(const Duration(hours: 1));
    expect(tries, hasLength(3));
  });

  testWidgets('a timeout: once, 30 s later, and that is the last', (
    tester,
  ) async {
    final tries = <int>[];
    final r = retries([_timedOut, _lost], tries);
    r.ended(r.start(), _timedOut);
    await tester.pump(_s * 30 - _ms);
    expect(tries, isEmpty);
    await tester.pump(_ms);
    expect(tries, hasLength(1));
    await tester.pump(const Duration(hours: 1));
    expect(tries, hasLength(1));
  });

  testWidgets('lost and then timed out: 3 tries in all', (tester) async {
    final tries = <int>[];
    final r = retries([_timedOut, _lost], tries);
    r.ended(r.start(), _lost);
    await tester.pump(_s);
    await tester.pump(_s * 30);
    await tester.pump(const Duration(hours: 1));
    expect(tries, hasLength(2));
  });

  testWidgets('any other end ends the series', (tester) async {
    final tries = <int>[];
    final r = retries([null], tries);
    r.ended(r.start(), _lost);
    await tester.pump(_s);
    await tester.pump(const Duration(hours: 1));
    expect(tries, hasLength(1));
  });

  testWidgets('a new series drops the waiting try and starts over', (
    tester,
  ) async {
    final tries = <int>[];
    final r = retries([], tries);
    final old = r.start();
    r.ended(old, _timedOut);
    final next = r.start();
    await tester.pump(const Duration(minutes: 1));
    expect(tries, isEmpty);
    // The old try's end no longer counts; the new series has all its tries.
    r.ended(old, _lost);
    await tester.pump(const Duration(minutes: 1));
    expect(tries, isEmpty);
    r.ended(next, _lost);
    await tester.pump(_s);
    expect(tries, [next]);
  });

  testWidgets('cancelled: nothing waits and a running try schedules nothing', (
    tester,
  ) async {
    final tries = <int>[];
    final r = retries([], tries);
    final series = r.start();
    r
      ..ended(series, _lost)
      ..cancel()
      ..ended(series, _lost);
    await tester.pump(const Duration(minutes: 1));
    expect(tries, isEmpty);
  });

  testWidgets('paused: the waiting try is held until resumed', (tester) async {
    final tries = <int>[];
    final r = retries([], tries);
    final series = r.start();
    r
      ..ended(series, _lost)
      ..hold();
    await tester.pump(const Duration(minutes: 1));
    expect(tries, isEmpty);
    r.release();
    expect(tries, [series]);
  });

  testWidgets('a try that fails while paused is held too', (tester) async {
    final tries = <int>[];
    final r = retries([], tries);
    final series = r.start();
    r
      ..hold()
      ..ended(series, _lost);
    await tester.pump(const Duration(minutes: 1));
    expect(tries, isEmpty);
    r.release();
    expect(tries, [series]);
  });

  testWidgets('resumed with nothing held, and cancelled while paused', (
    tester,
  ) async {
    final tries = <int>[];
    final r = retries([], tries);
    r
      ..hold()
      ..release()
      ..ended(r.start(), _lost)
      ..hold()
      ..cancel()
      ..release();
    await tester.pump(const Duration(minutes: 1));
    expect(tries, isEmpty);
  });
}
