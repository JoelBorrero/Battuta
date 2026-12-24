import 'dart:async';
import 'dart:io';

import 'package:battuta/features/auth/data/active_account_guard.dart';
import 'package:battuta/features/auth/domain/entities/user_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  UserProfile profile({DateTime? deactivatedAt}) => UserProfile(
    id: 'u1',
    username: 'jane',
    displayName: 'Jane',
    deactivatedAt: deactivatedAt,
  );

  test('a deactivated profile signs the session out immediately', () async {
    var signedOut = 0;
    final guard = ActiveAccountGuard(
      currentUserId: () => 'u1',
      isUserGone: () async => false,
      fetchProfile: () async => profile(deactivatedAt: DateTime.utc(2026)),
      signOut: () async => signedOut++,
    );
    expect(await guard.enforce(), isFalse);
    expect(signedOut, 1);
  });

  test('an active profile keeps the session', () async {
    var signedOut = 0;
    final guard = ActiveAccountGuard(
      currentUserId: () => 'u1',
      isUserGone: () async => false,
      fetchProfile: () async => profile(),
      signOut: () async => signedOut++,
    );
    expect(await guard.enforce(), isTrue);
    expect(signedOut, 0);
  });

  test(
    'offline, or a missing profile of an existing user, keeps the session',
    () async {
      var signedOut = 0;
      final failing = ActiveAccountGuard(
        currentUserId: () => 'u1',
        isUserGone: () async => false,
        fetchProfile: () async => throw Exception('offline'),
        signOut: () async => signedOut++,
      );
      final missing = ActiveAccountGuard(
        currentUserId: () => 'u1',
        isUserGone: () async => false,
        fetchProfile: () async => null,
        signOut: () async => signedOut++,
      );
      expect(await failing.enforce(), isTrue);
      expect(await missing.enforce(), isTrue);
      expect(signedOut, 0);
    },
  );

  test('a failing sign-out still reports the account as deactivated', () async {
    final guard = ActiveAccountGuard(
      currentUserId: () => 'u1',
      isUserGone: () async => false,
      fetchProfile: () async => profile(deactivatedAt: DateTime.utc(2026)),
      signOut: () async => throw Exception('network'),
    );
    expect(await guard.enforce(), isFalse);
  });

  test('calls for the same user share one check', () async {
    final answer = Completer<UserProfile?>();
    var reads = 0;
    final guard = ActiveAccountGuard(
      currentUserId: () => 'u1',
      isUserGone: () async => false,
      fetchProfile: () {
        reads++;
        return answer.future;
      },
      signOut: () async {},
    );
    final first = guard.enforce();
    final second = guard.enforce(waitAgain: false);
    answer.complete(profile());

    expect(await first, isTrue);
    expect(await second, isTrue);
    expect(reads, 1);
    expect(await guard.enforce(), isTrue);
    expect(reads, 2);
  });

  test('a user who changed while the check waited is left alone', () async {
    for (final deactivated in [true, false]) {
      var user = 'u1';
      var signedOut = 0;
      final guard = ActiveAccountGuard(
        currentUserId: () => user,
        isUserGone: () async {
          user = 'u2';
          return true;
        },
        fetchProfile: () async {
          if (!deactivated) return null;
          user = 'u2';
          return profile(deactivatedAt: DateTime.utc(2026));
        },
        signOut: () async => signedOut++,
      );

      expect(await guard.enforce(), isTrue);
      expect(signedOut, 0, reason: 'deactivated: $deactivated');
    }
  });

  testWidgets('a check gets 10 seconds, and a late answer does nothing', (
    tester,
  ) async {
    final answer = Completer<UserProfile?>();
    var reads = 0;
    var signedOut = 0;
    final guard = ActiveAccountGuard(
      currentUserId: () => 'u1',
      isUserGone: () async => true,
      fetchProfile: () {
        reads++;
        return answer.future;
      },
      signOut: () async => signedOut++,
    );
    bool? keep;
    unawaited(guard.enforce().then((value) => keep = value));

    await tester.pump(const Duration(seconds: 9));
    expect(keep, isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(keep, isTrue);

    // The start does not wait a second time for the same silence.
    bool? again;
    unawaited(guard.enforce(waitAgain: false).then((value) => again = value));
    await tester.pump();
    expect(again, isTrue);
    expect(reads, 1);

    answer.complete(null);
    await tester.pump();
    expect(signedOut, 0);
  });

  testWidgets('a sign-out that never answers does not hold the caller', (
    tester,
  ) async {
    final guard = ActiveAccountGuard(
      currentUserId: () => 'u1',
      isUserGone: () async => true,
      fetchProfile: () async => null,
      signOut: () => Completer<void>().future,
    );
    bool? keep;
    unawaited(guard.enforce().then((value) => keep = value));

    await tester.pump(const Duration(seconds: 10));
    expect(keep, isFalse);
  });

  test('a check that found no connection is not waited for again', () async {
    for (final (error, secondRead) in [
      (const SocketException('Connection refused') as Object, false),
      (Exception('odd answer'), true),
    ]) {
      var reads = 0;
      final guard = ActiveAccountGuard(
        currentUserId: () => 'u1',
        isUserGone: () async => false,
        fetchProfile: () async {
          reads++;
          throw error;
        },
        signOut: () async {},
      );
      expect(await guard.enforce(), isTrue);
      expect(await guard.enforce(waitAgain: false), isTrue);
      expect(reads, secondRead ? 2 : 1, reason: '$error');
    }
  });
}
