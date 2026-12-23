import 'dart:async';

import 'package:battuta/core/database/account_scoped_stream.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_account_session.dart';

void main() {
  test('a listener that leaves while the old account\'s stream is closing '
      'leaves nothing subscribed', () async {
    final session = FakeAccountSession('a');
    final closing = Completer<void>();
    final sources = <String?, StreamController<int>>{};
    final subscription = watchForAccount(session, (account) {
      // The first account's stream is slow to close, as a query can be.
      sources[account] = StreamController<int>(
        onCancel: account == 'a' ? () => closing.future : null,
      );
      return sources[account]!.stream;
    }).listen((_) {});
    await pumpEventQueue();

    session.signInAs('b');
    await pumpEventQueue();
    final cancelled = subscription.cancel();
    closing.complete();
    await cancelled;
    await pumpEventQueue();

    expect(sources['a']!.hasListener, isFalse);
    expect(sources['b']?.hasListener ?? false, isFalse);
  });
}
