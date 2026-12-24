/// Signing out an account that is gone, and saying why a session ended: the
/// app's own providers on a real `SupabaseClient` and a real database.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:battuta/app/account_lifecycle.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/services/supabase_client_manager.dart';
import 'package:battuta/features/auth/presentation/providers/account_notice_provider.dart';
import 'package:battuta/features/auth/presentation/providers/auth_provider.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../support/app_harness.dart';
import '../../support/fake_sync_backend.dart';

const _me = '11111111-1111-4111-8111-111111111111';
const _them = '22222222-2222-4222-8222-222222222222';

class _Manager extends SupabaseClientManager {
  _Manager(this.fake);

  /// `null`: no server is configured.
  final SupabaseClient? fake;

  @override
  SupabaseClient? get client => fake;
}

/// The auth endpoint's answer for a user that does not exist.
(int, String) _noSuchUser() => (
  403,
  jsonEncode({
    'code': 403,
    'error_code': 'user_not_found',
    'msg': 'User from sub claim in JWT does not exist',
  }),
);

(int, String) _authError(int status, String code) =>
    (status, jsonEncode({'code': status, 'error_code': code, 'msg': code}));

/// The app's account wiring on [server].
class _App {
  _App._(this.server, this.client, this.db, this.coordinator, this.container);

  final FakeSyncBackend server;
  final SupabaseClient client;
  final AppDatabase db;
  final FakeCoordinator coordinator;
  final ProviderContainer container;

  static Future<_App> start({
    void Function(FakeSyncBackend server)? server,
    bool signedIn = true,
    bool expired = false,
    bool lifecycle = true,
  }) async {
    final backend = FakeSyncBackend(_me);
    server?.call(backend);
    final client = signedIn
        ? await signedInClient(_me, backend, expired: expired)
        : SupabaseClient(
            'http://localhost:54321',
            'anon',
            httpClient: backend,
            authOptions: const AuthClientOptions(
              authFlowType: AuthFlowType.implicit,
            ),
          );
    final db = AppDatabase(NativeDatabase.memory());
    await _seed(db);
    final coordinator = FakeCoordinator();
    final container = ProviderContainer(
      overrides: [
        supabaseClientManagerProvider.overrideWithValue(_Manager(client)),
        appDatabaseProvider.overrideWithValue(db),
        organizationsSyncCoordinatorProvider.overrideWithValue(coordinator),
      ],
    );
    container.listen(currentUserProvider, (_, _) {});
    if (lifecycle) container.listen(accountLifecycleProvider, (_, _) {});
    return _App._(backend, client, db, coordinator, container);
  }

  /// For a test on the fake clock. The closing is not awaited: the SDK's never
  /// completes there.
  Future<void> disposeOn(WidgetTester tester) async {
    client.auth.stopAutoRefresh();
    container.dispose();
    unawaited(client.dispose());
    unawaited(db.close());
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> dispose() async {
    container.dispose();
    await client.dispose();
    await db.close();
  }

  String? get userId => client.auth.currentUser?.id;

  AccountNotice? get notice => container.read(accountNoticeProvider);

  CloudSyncStatus get syncStatus => container.read(cloudSyncProvider).status;

  Future<bool> enforce() =>
      container.read(authRepositoryProvider).enforceActiveAccount();

  /// Every song, score and setlist row, and the undecided copies of notes.
  Future<List<Object>> rows() async => [
    ...await (db.select(
      db.songs,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get(),
    ...await db.select(db.scores).get(),
    ...await db.select(db.setlists).get(),
    ...await (db.select(
      db.cacheRecords,
    )..where((t) => t.recordKind.equals('score_conflict'))).get(),
  ];

  /// The copies of backend rows; the undecided notes are not one.
  Future<int> cacheRows() async => (await (db.select(
    db.cacheRecords,
  )..where((t) => t.recordKind.equals('score_conflict').not())).get()).length;

  /// Synced, unsent and never claimed songs, a score, a setlist with notes and
  /// a cached organization.
  static Future<void> _seed(AppDatabase db) async {
    Future<void> song(
      String id, {
      String? account = _me,
      bool dirty = false,
      String? stamp = '2026-01-01T00:00:00.000Z',
    }) => db
        .into(db.songs)
        .insert(
          SongsCompanion.insert(
            id: id,
            title: 'Song $id',
            artist: 'a',
            key: 'C',
            tempo: 100,
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
            notes: Value('notes of $id'),
            accountId: Value(account),
            ownerId: Value(account),
            isDirty: Value(dirty),
            remoteUpdatedAt: Value(stamp),
          ),
        );
    await song('synced');
    await song('dirty', dirty: true);
    await song('never-uploaded', dirty: true, stamp: null);
    await song('local', account: null, stamp: null);
    await db
        .into(db.scores)
        .insert(
          ScoresCompanion.insert(
            id: 'score',
            songId: const Value('synced'),
            title: 'Score',
            timeSignatureJson: '{}',
            keySignature: 'C',
            tempo: 100,
            sectionsJson: '[]',
            updatedAt: DateTime(2026),
          ),
        );
    await db
        .into(db.setlists)
        .insert(
          SetlistsCompanion.insert(
            id: 'set',
            title: 'Set',
            description: const Value('set notes'),
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
            accountId: const Value(_me),
          ),
        );
    await db
        .into(db.cacheRecords)
        .insert(
          CacheRecordsCompanion.insert(
            accountId: _me,
            recordKind: 'organization',
            recordId: 'org',
            json: '{}',
          ),
        );
    await db
        .into(db.cacheRecords)
        .insert(
          CacheRecordsCompanion.insert(
            accountId: _me,
            recordKind: 'score_conflict',
            recordId: 'synced',
            json: '{"id":"cloud-copy"}',
          ),
        );
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  /// Waits, in real time, for [condition]: how long the requests and the
  /// database take depends on how busy the machine is, so no fixed sleeps.
  Future<void> until(
    FutureOr<bool> Function() condition, {
    required String what,
  }) async {
    final watch = Stopwatch()..start();
    while (!await condition()) {
      if (watch.elapsed > const Duration(seconds: 20)) {
        fail('Timed out waiting for $what');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Lets the queued timers and microtasks run.
  Future<void> turn() => Future<void>.delayed(Duration.zero);

  /// The sync that follows the start has ended.
  Future<void> started(_App app) => until(
    () =>
        app.syncStatus != CloudSyncStatus.idle &&
        app.syncStatus != CloudSyncStatus.syncing,
    what: 'the start',
  );

  /// The app has seen the sign-out: it dropped the organization copies.
  Future<void> signedOut(_App app) =>
      until(() async => await app.cacheRows() == 0, what: 'the sign-out');

  group('a gone account', () {
    void gone(FakeSyncBackend server) => server
      ..profile = null
      ..authAnswer = (endpoint) =>
          endpoint == 'logout' ? (204, '') : _noSuchUser();

    test('is signed out and told why; nothing on the device changes', () async {
      final app = await _App.start(server: gone, lifecycle: false);
      addTearDown(app.dispose);
      final before = await app.rows();
      final check = app.enforce();
      app.container.listen(accountLifecycleProvider, (_, _) {});

      expect(await check, isFalse);
      await signedOut(app);
      // The start's own task was queued before this, so it has ended.
      await turn();

      expect(app.userId, isNull);
      expect(app.notice, AccountNotice.gone);
      expect(await app.rows(), before);
      expect(await app.cacheRows(), 0);
      expect(app.server.writes, isEmpty);
      expect(app.coordinator.starts, 0);
      expect(app.syncStatus, CloudSyncStatus.idle);
    });

    test('is detected when my profile is read and there is none', () async {
      final app = await _App.start(lifecycle: false);
      addTearDown(app.dispose);
      expect(app.userId, _me);
      gone(app.server);

      expect(
        await app.container.read(authRepositoryProvider).fetchMyProfile(),
        isNull,
      );
      await until(() => app.userId == null, what: 'the sign-out');

      expect(app.userId, isNull);
      expect(app.notice, AccountNotice.gone);
    });

    test('is detected when a sync stops for it', () async {
      final app = await _App.start();
      addTearDown(app.dispose);
      await started(app);
      expect(app.userId, _me);
      final before = await app.rows();
      gone(app.server);

      await app.container.read(cloudSyncProvider.notifier).triggerSync();
      await signedOut(app);

      expect(app.userId, isNull);
      expect(app.notice, AccountNotice.gone);
      expect(await app.rows(), before);
    });

    test('a deactivated one is detected when a sync stops for it', () async {
      final app = await _App.start();
      addTearDown(app.dispose);
      await started(app);
      app.server.profile = {
        ...app.server.profile!,
        'deactivated_at': '2026-01-02T00:00:00Z',
      };

      await app.container.read(cloudSyncProvider.notifier).triggerSync();
      await signedOut(app);

      expect(app.userId, isNull);
      expect(app.notice, AccountNotice.deactivated);
    });
  });

  group('anything else keeps the session', () {
    final answers = <String, void Function(FakeSyncBackend)>{
      'offline': (s) => s.online = false,
      // A failed read is not "no row", whatever the other question answers.
      'the profile read is refused': (s) => s
        ..profileError = 403
        ..authAnswer = (_) => _noSuchUser(),
      'the profile read fails on the server': (s) => s
        ..profileError = 500
        ..authAnswer = (_) => _noSuchUser(),
      'a user who exists without a profile': (s) => s.profile = null,
      for (final (name, answer) in [
        ('a server error', _authError(500, 'unexpected_failure')),
        ('too many requests', _authError(429, 'over_request_rate_limit')),
        ('a bad token', _authError(403, 'bad_jwt')),
        ('a closed session', _authError(403, 'session_not_found')),
        ('not JSON', (403, '<html>Sign in to the Wi-Fi</html>')),
        ('a web page with status 200', (200, '<html></html>')),
        ('an empty answer', (404, '')),
      ])
        'asking for the user: $name': (s) => s
          ..profile = null
          ..authAnswer = (_) => answer,
      'asking for the user: the connection drops': (s) => s
        ..profile = null
        ..authAnswer = (_) => throw const SocketException('gone'),
    };

    for (final MapEntry(:key, :value) in answers.entries) {
      test(key, () async {
        final app = await _App.start(server: value, lifecycle: false);
        addTearDown(app.dispose);
        final before = await app.rows();

        // A sign-out would have happened before the check answers.
        expect(await app.enforce(), isTrue);

        expect(app.userId, _me);
        expect(app.notice, isNull);
        expect(await app.rows(), before);
        expect(await app.cacheRows(), 1);
      });
    }
  });

  group('at the start', () {
    /// A server that does not answer until [held] completes, and then says
    /// that the account is gone.
    Completer<void> hold(FakeSyncBackend server) {
      final held = Completer<void>();
      server
        ..profile = null
        ..authAnswer = ((_) => _noSuchUser())
        ..onRequest = (method, name, url) => held.future;
      return held;
    }

    testWidgets('a silent server delays it by 10 seconds, and its late "gone" '
        'does nothing', (tester) async {
      late Completer<void> held;
      final app = await _App.start(server: (s) => held = hold(s));

      await tester.pump();
      await tester.pump(const Duration(seconds: 9));
      expect(app.coordinator.starts, 0);
      expect(app.syncStatus, CloudSyncStatus.idle);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(app.coordinator.starts, 1);
      expect(app.syncStatus, CloudSyncStatus.syncing);

      held.complete();
      await tester.pump(const Duration(seconds: 1));
      // The held requests were answered: the sync that was waiting finds the
      // account gone and checks again. Nothing is started a second time.
      expect(app.coordinator.starts, 1);
      await app.disposeOn(tester);
    });

    testWidgets('a silent server and an expired token keep the session', (
      tester,
    ) async {
      final app = await _App.start(
        server: (s) => s.onRequest = (_, _, _) => Completer<void>().future,
        expired: true,
      );
      // Past the account check, the probe and the renewal.
      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 20));
      expect(app.userId, _me);
      expect(app.notice, isNull);
      expect(app.syncStatus, CloudSyncStatus.offline);

      // The network is back, so that gotrue stops trying to renew.
      app.server.onRequest = null;
      await tester.pump(const Duration(minutes: 1));
      await app.disposeOn(tester);
    });

    testWidgets('a late answer alone does nothing', (tester) async {
      late Completer<void> held;
      final app = await _App.start(
        server: (s) => held = hold(s),
        lifecycle: false,
      );
      bool? keep;
      unawaited(app.enforce().then((value) => keep = value));
      await tester.pump(const Duration(seconds: 10));
      expect(keep, isTrue);

      held.complete();
      await tester.pump(const Duration(seconds: 1));

      expect(app.userId, _me);
      expect(app.notice, isNull);
      expect(app.server.userReads, 0);
      await app.disposeOn(tester);
    });

    test('offline with an expired token keeps the session', () async {
      final app = await _App.start(
        server: (s) => s.online = false,
        expired: true,
      );
      addTearDown(app.dispose);
      while (app.syncStatus != CloudSyncStatus.offline) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(app.userId, _me);
      expect(app.notice, isNull);
    });

    test('another user signing in while it waits stays, and nothing starts '
        'twice', () async {
      final held = Completer<void>();
      var waiting = false;
      final app = await _App.start(
        server: (s) => s
          ..profile = null
          ..authAnswer = ((endpoint) => switch (endpoint) {
            'user' => _noSuchUser(),
            _ => (204, ''),
          })
          ..onRequest = (method, name, url) {
            // Only the reads about the first user wait.
            if (url.queryParameters['id'] != 'eq.$_me') return null;
            waiting = true;
            return held.future;
          },
      );
      addTearDown(app.dispose);
      await until(() => waiting, what: "the first user's check");
      final first = app.enforce();
      expect(app.coordinator.starts, 0);

      final other = await signedInClient(_them, app.server);
      addTearDown(other.dispose);
      app.server.profile = {
        'id': _them,
        'username': 'them',
        'display_name': 'Them',
        'deactivated_at': null,
      };
      await app.client.auth.recoverSession(
        jsonEncode(other.auth.currentSession!.toJson()),
      );
      await started(app);
      expect(app.coordinator.starts, 1);

      app.server.profile = null;
      held.complete();
      // The first user's check, and the start that waited for it, are over.
      expect(await first, isTrue);
      await turn();

      expect(app.userId, _them);
      expect(app.notice, isNull);
      expect(app.coordinator.starts, 1);
    });
  });

  group('"Your session ended"', () {
    /// The SDK refreshes the token, and the server refuses it.
    Future<void> expire(_App app) async {
      app.server.authAnswer = (endpoint) => endpoint == 'logout'
          ? (204, '')
          : _authError(400, 'refresh_token_not_found');
      await expectLater(
        app.client.auth.refreshSession(),
        throwsA(isA<AuthException>()),
      );
      await signedOut(app);
    }

    test('shows when a session ends by itself', () async {
      final app = await _App.start();
      addTearDown(app.dispose);
      await started(app);
      final before = await app.rows();

      await expire(app);

      expect(app.userId, isNull);
      expect(app.notice, AccountNotice.sessionEnded);
      expect(await app.rows(), before);
      expect(await app.cacheRows(), 0);
    });

    test('is not repeated to a new listener after it was cleared', () async {
      final app = await _App.start();
      addTearDown(app.dispose);
      await started(app);
      await expire(app);
      app.container.read(accountNoticeProvider.notifier).clear();

      app.container.invalidate(authStateChangesProvider);
      // The new listener was given every past event, the sign-out last.
      await until(() {
        final replayed = app.container.read(authStateChangesProvider);
        return !replayed.isLoading && replayed.value == null;
      }, what: 'the replay');

      expect(app.notice, isNull);
    });

    test('stays when the session ends right as the app starts it', () async {
      final app = await _App.start(lifecycle: false);
      addTearDown(app.dispose);
      app.container.listen(accountLifecycleProvider, (_, _) {});

      // Before the lifecycle's deferred clearing of old messages runs.
      unawaited(app.client.auth.signOut());
      app.container
          .read(accountNoticeProvider.notifier)
          .show(AccountNotice.sessionEnded);
      // Queued after the clearing, so it has run by now.
      await turn();

      expect(app.notice, AccountNotice.sessionEnded);
    });

    test('never shows after Sign out', () async {
      final app = await _App.start();
      addTearDown(app.dispose);
      await started(app);

      await app.container.read(authRepositoryProvider).signOut();
      await signedOut(app);

      expect(app.userId, isNull);
      expect(app.notice, isNull);
    });

    test('never shows on a first start', () async {
      final app = await _App.start(signedIn: false);
      addTearDown(app.dispose);
      // What supabase_flutter emits at a start without a stored session.
      // ignore: invalid_use_of_internal_member
      app.client.auth.notifyAllSubscribers(AuthChangeEvent.initialSession);
      await until(
        () => app.container.read(authStateChangesProvider).hasValue,
        what: 'the first event',
      );

      expect(app.notice, isNull);
    });

    test('never shows in local mode, without any server', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          supabaseClientManagerProvider.overrideWithValue(_Manager(null)),
          appDatabaseProvider.overrideWithValue(db),
        ],
      );
      addTearDown(container.dispose);
      container
        ..listen(currentUserProvider, (_, _) {})
        ..listen(accountLifecycleProvider, (_, _) {});
      await until(
        () => container.read(authStateChangesProvider).hasValue,
        what: 'the first event',
      );

      final repository = container.read(authRepositoryProvider);
      expect(await repository.enforceActiveAccount(), isTrue);
      expect(await repository.fetchMyProfile(), isNull);
      await repository.signOut();
      await turn();

      expect(container.read(accountNoticeProvider), isNull);
    });

    test('shows when the stored session cannot be read', () async {
      final app = await _App.start();
      addTearDown(app.dispose);
      await started(app);

      // The SDK's "sessionMissing".
      await expectLater(
        app.client.auth.recoverSession('{}'),
        throwsA(isA<AuthException>()),
      );
      await signedOut(app);

      expect(app.userId, isNull);
      expect(app.notice, AccountNotice.sessionEnded);
    });

    test('never shows while offline', () async {
      final app = await _App.start();
      addTearDown(app.dispose);
      await started(app);
      app.server.online = false;

      // The SDK keeps trying for a while and keeps the session.
      await expectLater(
        app.client.auth.refreshSession(),
        throwsA(isA<AuthRetryableFetchException>()),
      );
      await turn();

      expect(app.userId, _me);
      expect(app.notice, isNull);
    });

    test('never covers the "deactivated" or "account gone" message', () async {
      for (final reason in [AccountNotice.deactivated, AccountNotice.gone]) {
        final app = await _App.start();
        addTearDown(app.dispose);
        await started(app);
        app.container.read(accountNoticeProvider.notifier).show(reason);

        await expire(app);

        expect(app.notice, reason);
      }
    });
  });
}
