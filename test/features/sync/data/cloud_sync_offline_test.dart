import 'dart:async';
import 'dart:io';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/core/services/supabase_client_manager.dart';
import 'package:battuta/core/utils/quiet_retries.dart';
import 'package:battuta/features/organizations/data/supabase_account_session.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/sync/data/supabase_cloud_sync_service.dart';
import 'package:battuta/features/sync/data/sync_context.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../support/fake_sync_backend.dart';

/// An HTTP client for a device in Airplane Mode.
class _NoNetwork extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    throw const SocketException('Failed host lookup');
  }
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Song song(String id) => Song(
    id: id,
    title: 'Offline $id',
    artist: 'a',
    key: 'C',
    tempo: 100,
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );

  test('signed out: offline result, local data and flags untouched', () async {
    final client = SupabaseClient(
      'http://localhost:54321',
      'anon',
      httpClient: _NoNetwork(),
    );
    addTearDown(client.dispose);
    final service = SupabaseCloudSyncService(
      db: db,
      clientManager: SupabaseClientManager(),
      clientProvider: () => client,
    );
    await DriftSongRepository(db).saveSong(song('a'));
    final result = await service.syncAll();
    expect(result.isOffline, isTrue);
    final row = await db.select(db.songs).getSingle();
    // Not even claimed: claiming needs an account.
    expect(row.accountId, isNull);
  });

  for (final (name, noConnection, expired) in const [
    ('host lookup', SocketException('Failed host lookup'), false),
    ('refused', SocketException('Connection refused'), false),
    ('expired token', SocketException('Connection refused'), true),
  ]) {
    test('signed in without a connection ($name): offline, local saves are '
        'never blocked', () async {
      final server = FakeSyncBackend('11111111-1111-4111-8111-111111111111')
        ..online = false
        ..noConnection = noConnection;
      final client = await signedInClient(
        server.userId,
        server,
        expired: expired,
      );
      addTearDown(client.dispose);
      expect(
        client.auth.currentUser?.id,
        '11111111-1111-4111-8111-111111111111',
      );

      final service = SupabaseCloudSyncService(
        db: db,
        clientManager: SupabaseClientManager(),
        clientProvider: () => client,
      );
      // Made before signing in: it belongs to no account yet.
      await DriftSongRepository(db).saveSong(song('before'));
      final songs = DriftSongRepository(
        db,
        session: SupabaseAccountSession(() => client),
      );

      final result = await service.syncAll();
      expect(result.isOffline, isTrue);
      expect(result.isSuccess, isFalse);
      expect(service.isSyncing, isFalse);
      expect(service.lastSyncedAt, isNull);

      expect(server.requests, greaterThan(0));
      // Nothing was claimed: the account could not be checked. The song keeps
      // its id and stays visible and editable.
      var row = await db.select(db.songs).getSingle();
      expect(row.id, 'before');
      expect(row.accountId, isNull);
      expect(row.ownerId, isNull);
      expect((await songs.getAllSongs()).getRight().toNullable(), hasLength(1));
      expect((await songs.saveSong(song('before'))).isRight(), isTrue);
      expect((await songs.saveSong(song('after'))).isRight(), isTrue);
      expect(await db.select(db.songs).get(), hasLength(2));

      // A second try after the failure is allowed (the lock was released).
      expect((await service.syncAll()).isOffline, isTrue);

      // The next sync that connects claims it.
      server.online = true;
      expect((await service.syncAll()).isSuccess, isTrue);
      row = await (db.select(
        db.songs,
      )..where((t) => t.title.equals('Offline before'))).getSingle();
      expect(row.accountId, server.userId);
      expect(row.ownerId, server.userId);
      expect(row.id, isNot('before')); // legacy id replaced by a UUID
      expect(client.auth.currentUser?.id, server.userId);
    });
  }

  test(
    'the result says whether the connection was lost or timed out',
    () async {
      final server = FakeSyncBackend('11111111-1111-4111-8111-111111111111')
        ..online = false;
      final client = await signedInClient(server.userId, server);
      addTearDown(client.dispose);
      final service = SupabaseCloudSyncService(
        db: db,
        clientManager: SupabaseClientManager(),
        clientProvider: () => client,
      );

      server.noConnection = const SocketException('Connection refused');
      expect((await service.syncAll()).connection, ConnectionLoss.lost);
      server.noConnection = const SocketException(
        'HTTP connection timed out after 0:00:08.000000',
      );
      expect((await service.syncAll()).connection, ConnectionLoss.timedOut);
      server.online = true;
      await client.auth.signOut(scope: SignOutScope.local);
      expect((await service.syncAll()).connection, isNull);
    },
  );

  group('an expired token on a working connection', () {
    const me = '11111111-1111-4111-8111-111111111111';

    Future<(FakeSyncBackend, SupabaseClient, SupabaseCloudSyncService)>
    setUpSync({void Function(FakeSyncBackend server)? server}) async {
      final backend = FakeSyncBackend(me);
      server?.call(backend);
      final client = await signedInClient(me, backend, expired: true);
      addTearDown(client.dispose);
      return (
        backend,
        client,
        SupabaseCloudSyncService(
          db: db,
          clientManager: SupabaseClientManager(),
          clientProvider: () => client,
        ),
      );
    }

    test(
      'a renewal dropped once is tried again, and the sync succeeds',
      () async {
        var renewals = 0;
        final (server, client, service) = await setUpSync(
          server: (s) => s.onRequest = (_, name, _) {
            if (name == 'token' && ++renewals == 1) {
              throw const SocketException('Connection reset');
            }
          },
        );
        final result = await service.syncAll();
        expect(result.isSuccess, isTrue);
        expect(renewals, 2);
        expect(client.auth.currentSession!.isExpired, isFalse);
        expect(server.profileReads, greaterThan(0));
      },
    );

    test(
      'a renewal already waiting between tries: the sync is offline',
      () async {
        final (server, client, service) = await setUpSync(
          server: (s) => s.online = false,
        );
        client.auth.getSession().ignore();
        final result = await service.syncAll();
        expect(result.isOffline, isTrue);
        expect(client.auth.currentUser?.id, me);
        expect(server.writes, isEmpty);
      },
    );

    test('a login page from the renewal keeps the session', () async {
      var renewals = 0;
      final again = Completer<void>();
      final (server, client, service) = await setUpSync(
        server: (s) => s
          ..authAnswer = ((_) => (200, '<html>Sign in to this network</html>'))
          ..onRequest = (_, name, _) {
            if (name == 'token' && ++renewals == 2) again.complete();
          },
      );
      // Ends only when gotrue gives up, after some 12 s.
      service.syncAll().ignore();
      // The page has been answered and read: gotrue asks once more.
      await again.future;
      expect(client.auth.currentUser?.id, me);
      expect(server.writes, isEmpty);
      expect(server.profileReads, 0);
    });

    test('a sign-out during the wait sends nothing', () async {
      final asked = Completer<void>();
      final answer = Completer<void>();
      final (server, client, service) = await setUpSync(
        server: (s) => s.onRequest = (_, name, _) async {
          if (name != 'token') return;
          if (!asked.isCompleted) asked.complete();
          await answer.future;
        },
      );
      final run = service.syncAll();
      await asked.future;
      await client.auth.signOut(scope: SignOutScope.local);
      answer.complete();
      expect((await run).isSuccess, isFalse);
      expect(server.profileReads, 0);
      expect(server.writes, isEmpty);
    });
  });

  group('SyncContext', () {
    SyncContext context(String? Function() current) => SyncContext(
      db: db,
      client: SupabaseClient(
        'http://localhost:54321',
        'anon',
        httpClient: _NoNetwork(),
      ),
      accountId: 'u1',
      currentAccount: current,
    );

    test('ensureCurrent stops a run once the account changed', () {
      var account = 'u1';
      final ctx = context(() => account);
      expect(ctx.ensureCurrent, returnsNormally);
      account = 'u2';
      expect(ctx.ensureCurrent, throwsA(isA<StaleAccountException>()));
      account = 'u1';
      expect(ctx.ensureCurrent, returnsNormally);
    });

    test('ensureCurrent also stops after a sign-out', () {
      final ctx = context(() => null);
      expect(ctx.ensureCurrent, throwsA(isA<StaleAccountException>()));
    });

    test(
      'a failing row is recorded and the run goes on; offline aborts',
      () async {
        final ctx = context(() => 'u1');
        await ctx.guardRow(
          'row',
          () async => throw const FormatException('bad'),
        );
        expect(ctx.errors, hasLength(1));
        await expectLater(
          ctx.guardRow('row', () async => throw const SocketException('down')),
          throwsA(
            isA<ServerFailure>().having(
              (f) => f.errorCode,
              'errorCode',
              BackendErrorCode.offline,
            ),
          ),
        );
        await expectLater(
          ctx.guardRow('row', () async => throw const StaleAccountException()),
          throwsA(isA<StaleAccountException>()),
        );
      },
    );
  });

  test('not_owner is a client side code, not a server one', () {
    expect(
      BackendErrorCode.documented,
      isNot(contains(BackendErrorCode.notOwner)),
    );
    expect(
      BackendErrorCode.notOwner.failure().errorCode,
      BackendErrorCode.notOwner,
    );
  });
}
