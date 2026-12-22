import 'package:battuta/core/platform/screen_wake_lock.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<bool> sent;
  late PluginScreenWakeLock lock;
  const first = 'first';
  const second = 'second';

  setUp(() {
    sent = [];
    lock = PluginScreenWakeLock(
      toggle: ({required enable}) async => sent.add(enable),
    );
  });

  test('stays on while either holder has it', () async {
    await lock.enable(first);
    await lock.enable(second);
    await lock.disable(first);
    expect(sent.last, isTrue);

    await lock.disable(second);
    expect(sent.last, isFalse);
  });

  test('releasing twice does not release for someone else', () async {
    await lock.enable(first);
    await lock.enable(second);
    await lock.disable(first);
    await lock.disable(first);
    expect(sent.last, isTrue);
  });

  test('releasing what was never taken leaves it off', () async {
    await lock.disable(first);
    expect(sent, [false]);
  });

  test('calls run in order and each reads the holders when it runs', () async {
    final enabled = lock.enable(first);
    final disabled = lock.disable(first);
    await Future.wait([enabled, disabled]);
    expect(sent.last, isFalse);
  });

  test('a failing plugin does not throw or stop later calls', () async {
    var calls = 0;
    final broken = PluginScreenWakeLock(
      toggle: ({required enable}) async {
        calls++;
        throw StateError('no plugin');
      },
    );

    await broken.enable(first);
    await broken.disable(first);
    expect(calls, 2);
  });
}
