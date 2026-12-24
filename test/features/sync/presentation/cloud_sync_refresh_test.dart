import 'dart:async';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/utils/quiet_retries.dart';
import 'package:battuta/features/auth/domain/entities/auth_user.dart';
import 'package:battuta/features/auth/presentation/providers/auth_provider.dart';
import 'package:battuta/features/organizations/data/organizations_remote_data_source.dart';
import 'package:battuta/features/organizations/presentation/providers/organization_data_providers.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_setlist_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_setlist_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/score/data/repositories/drift_score_repository.dart';
import 'package:battuta/features/sync/data/local_data_claim.dart';
import 'package:battuta/features/sync/domain/models/cloud_sync_result.dart';
import 'package:battuta/features/sync/domain/services/cloud_sync_service.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../../support/fake_account_session.dart';
import '../../../support/fake_auth_repository.dart';
import '../../organizations/data/test_support.dart';

class _Service implements CloudSyncService {
  _Service(this.result);

  CloudSyncResult result;

  @override
  bool get isSyncing => false;

  @override
  DateTime? get lastSyncedAt => null;

  @override
  Future<CloudSyncResult> syncAll({
    String? teamId,
    void Function()? onConnected,
  }) async => result;

  @override
  Future<CloudSyncResult> pushLocalChanges() async => result;

  @override
  Future<CloudSyncResult> pullRemoteChanges({String? teamId}) async => result;
}

/// Claims and renames the local songs for real, then loses the connection.
class _ClaimingService extends _Service {
  _ClaimingService(this.db) : super(CloudSyncResult.offline());

  final AppDatabase db;

  @override
  Future<CloudSyncResult> syncAll({
    String? teamId,
    void Function()? onConnected,
  }) async {
    await claimLocalData(db, 'u1');
    await migrateLegacySongIds(db, 'u1');
    return result;
  }
}

/// Renames an id that was renamed before, then loses the connection.
class _RenamingService extends _Service {
  _RenamingService(this.db) : super(CloudSyncResult.offline());

  final AppDatabase db;

  @override
  Future<CloudSyncResult> syncAll({
    String? teamId,
    void Function()? onConnected,
  }) async {
    db.renamedSongIds['song_1'] = 'second';
    return result;
  }
}

void renameThenOffline() {
  test('a sync that renamed songs and went offline reloads them', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final session = FakeAccountSession();
    final songs = DriftSongRepository(db, session: session);
    final setlists = DriftSetlistRepository(db, session: session);
    final notes = DriftScoreRepository(db, session: session);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        songRepositoryProvider.overrideWithValue(songs),
        setlistRepositoryProvider.overrideWithValue(setlists),
        cloudSyncServiceProvider.overrideWithValue(_ClaimingService(db)),
      ],
    );
    addTearDown(container.dispose);

    final old = Song(
      id: 'song_1',
      title: 'Held by an open page',
      artist: 'A',
      key: 'G',
      tempo: 80,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    await songs.saveSong(old);
    await setlists.saveSetlist(
      Setlist(
        id: 'list_1',
        title: 'Set',
        items: const [SetlistItem(id: 'item', songId: 'song_1', orderIndex: 0)],
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );
    container
      ..listen(repertoireProvider, (_, _) {})
      ..listen(setlistsProvider, (_, _) {});
    await container.read(repertoireProvider.future);
    await container.read(setlistsProvider.future);

    session.signInAs('u1');
    final result = await container
        .read(cloudSyncProvider.notifier)
        .triggerSync();
    expect(result.isOffline, isTrue);

    final newId = (await db.select(db.songs).getSingle()).id;
    expect(newId, isNot('song_1'));
    final listed = await container.read(repertoireProvider.future);
    expect(listed.single.id, newId);
    final sets = await container.read(setlistsProvider.future);
    expect(sets.single.items.single.songId, newId);

    // The open page saves the song and its notes under the old id.
    final notifier = container.read(repertoireProvider.notifier);
    expect(await notifier.updateSong(old.copyWith(tempo: 90)), isNull);
    final saved = await notes.saveNotes(
      'song_1',
      old.toScore(),
      expected: null,
      currentBasis: chordBasisOf(old),
      writtenFor: chordBasisOf(old),
    );
    expect(saved.isRight(), isTrue);

    final row = (await db.select(db.songs).get()).single;
    expect((row.id, row.tempo), (newId, 90));
    expect((await db.select(db.scores).get()).single.songId, newId);

    expect(await notifier.deleteSong('song_1'), isNull);
    expect(await container.read(repertoireProvider.future), isEmpty);
  });
}

void importDuringRename() {
  test('an import while the list still has the old id lists it once', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final session = FakeAccountSession()..signInAs('u1');
    final songs = DriftSongRepository(db, session: session);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        songRepositoryProvider.overrideWithValue(songs),
      ],
    );
    addTearDown(container.dispose);
    final old = Song(
      id: 'song_1',
      title: 'Song',
      artist: 'A',
      key: 'G',
      tempo: 80,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    await songs.saveSong(old);
    container.listen(repertoireProvider, (_, _) {});
    await container.read(repertoireProvider.future);

    await migrateLegacySongIds(db, 'u1');
    // The import asked about the stored song, so it writes under its new id.
    await container.read(repertoireProvider.notifier).importSongs([
      old.copyWith(id: db.renamedSongIds['song_1']!, tempo: 90),
    ]);

    final listed = await container.read(repertoireProvider.future);
    expect(listed.map((s) => (s.id, s.tempo)), [
      (db.renamedSongIds['song_1'], 90),
    ]);
  });
}

/// A sync whose runs the test ends one by one.
class _Runs extends _Service {
  _Runs() : super(CloudSyncResult.success());

  final runs = <Completer<CloudSyncResult>>[];
  final connected = <void Function()?>[];

  @override
  Future<CloudSyncResult> syncAll({
    String? teamId,
    void Function()? onConnected,
  }) {
    final run = Completer<CloudSyncResult>();
    runs.add(run);
    connected.add(onConnected);
    return run.future;
  }

  /// Ends the last run: lost, or successfully with [connection] `null`.
  Future<void> end(
    WidgetTester tester, [
    ConnectionLoss? connection = ConnectionLoss.lost,
  ]) async {
    runs.last.complete(
      connection == null
          ? CloudSyncResult.success()
          : CloudSyncResult.offline(connection: connection),
    );
    await tester.pump();
  }
}

/// Coming back by itself after "offline".
void recovery() {
  late _Runs service;
  late FakeAuthRepository auth;
  late ProviderContainer container;
  late CloudSyncNotifier sync;

  CloudSyncStatus status() => container.read(cloudSyncProvider).status;

  Future<void> start(WidgetTester tester) async {
    service = _Runs();
    auth = FakeAuthRepository(
      user: const AuthUser(id: 'a', email: 'a@x.com'),
    );
    final db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        authRepositoryProvider.overrideWithValue(auth),
        cloudSyncServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(db.close);
    addTearDown(container.dispose);
    container.listen(cloudSyncProvider, (_, _) {});
    sync = container.read(cloudSyncProvider.notifier);
    unawaited(sync.triggerSync());
    await tester.pump();
  }

  /// The session's change reaches the providers through a zero timer.
  Future<void> signOut(WidgetTester tester) async {
    auth.emit(null);
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('a quiet retry shows offline until the server answered', (
    tester,
  ) async {
    await start(tester);
    await service.end(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(service.runs, hasLength(2));
    expect((status(), sync.isRunning), (CloudSyncStatus.offline, true));

    service.connected.last!();
    expect(status(), CloudSyncStatus.syncing);
    await service.end(tester, null);
    expect((status(), sync.isRunning), (CloudSyncStatus.success, false));
    await tester.pump(const Duration(minutes: 1));
    expect(service.runs, hasLength(2));
  });

  testWidgets('a connection that stays lost is tried 4 times in all', (
    tester,
  ) async {
    await start(tester);
    for (var i = 0; i < 6; i++) {
      if (!service.runs.last.isCompleted) await service.end(tester);
      await tester.pump(const Duration(minutes: 1));
    }
    expect(service.runs, hasLength(4));
  });

  testWidgets('a result without a lost connection starts no series', (
    tester,
  ) async {
    await start(tester);
    service.runs.last.complete(CloudSyncResult.offline(reason: 'sign in'));
    await tester.pump(const Duration(minutes: 1));
    expect(service.runs, hasLength(1));
  });

  testWidgets('a tap during a quiet retry joins it, and its end counts for '
      'the new series', (tester) async {
    await start(tester);
    for (final wait in [1, 2, 4]) {
      await service.end(tester);
      await tester.pump(Duration(seconds: wait));
    }
    // The last try of the first series.
    expect((service.runs.length, status()), (4, CloudSyncStatus.offline));
    unawaited(sync.triggerSync());
    await tester.pump();
    expect((service.runs.length, status()), (4, CloudSyncStatus.syncing));
    await service.end(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(service.runs, hasLength(5));
    await service.end(tester, null);
  });

  testWidgets('held in the background, run at once in front', (tester) async {
    await start(tester);
    await service.end(tester);
    sync.hold();
    await tester.pump(const Duration(minutes: 1));
    expect(service.runs, hasLength(1));
    sync.release();
    expect(service.runs, hasLength(2));
    await service.end(tester, null);
  });

  testWidgets('a sign-out between two tries ends the series', (tester) async {
    await start(tester);
    await service.end(tester);
    await signOut(tester);
    await tester.pump(const Duration(minutes: 1));
    expect(service.runs, hasLength(1));
  });

  testWidgets('a sign-out while held drops the held try', (tester) async {
    await start(tester);
    await service.end(tester);
    sync.hold();
    await signOut(tester);
    sync.release();
    await tester.pump(const Duration(minutes: 1));
    expect(service.runs, hasLength(1));
  });

  testWidgets('a sign-out during a try that ends lost: no other', (
    tester,
  ) async {
    await start(tester);
    await signOut(tester);
    await service.end(tester);
    await tester.pump(const Duration(minutes: 1));
    expect(service.runs, hasLength(1));
  });

  testWidgets('dispose drops the waiting try', (tester) async {
    await start(tester);
    await service.end(tester);
    container.dispose();
    await tester.pump(const Duration(minutes: 1));
    expect(service.runs, hasLength(1));
  });

  testWidgets('dispose during a try that ends lost: no other', (tester) async {
    await start(tester);
    container.dispose();
    await service.end(tester);
    await tester.pump(const Duration(minutes: 1));
    expect(service.runs, hasLength(1));
  });

  testWidgets('another account does not join a sync that hangs: it runs '
      'after it', (tester) async {
    await start(tester);
    auth.emit(const AuthUser(id: 'b', email: 'b@x.com'));
    await tester.pump();
    CloudSyncResult? mine;
    unawaited(sync.triggerSync().then((r) => mine = r));
    unawaited(sync.triggerSync());
    await tester.pump();
    expect(service.runs, hasLength(1));

    // The old account's run ends lost: it starts no series of its own.
    await service.end(tester);
    expect(service.runs, hasLength(2));
    expect(mine, isNull);
    await service.end(tester, null);
    expect(mine!.isSuccess, isTrue);
    await tester.pump(const Duration(minutes: 1));
    expect(service.runs, hasLength(2));
  });
}

/// Counts the runs of a service that answers with [_Service.result].
class _Counting extends _Service {
  _Counting() : super(CloudSyncResult.offline(reason: 'no series of tries'));

  int syncs = 0;

  @override
  Future<CloudSyncResult> syncAll({
    String? teamId,
    void Function()? onConnected,
  }) async {
    syncs++;
    return result;
  }
}

/// The app's own wiring of "realtime is back" to the sync.
void reconnection() {
  test('realtime coming back runs a sync, only when offline', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final service = _Counting();
    final remote = MockOrganizationsRemote();
    when(remote.changes).thenAnswer((_) => const Stream.empty());
    when(() => remote.myOrganizations(includeArchived: true))
        .thenAnswer((_) async => throw Exception('not asked for here'));
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        accountSessionProvider.overrideWithValue(FakeSession('a')),
        organizationsRemoteDataSourceProvider.overrideWithValue(remote),
        cloudSyncServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);
    final coordinator = container.read(organizationsSyncCoordinatorProvider);
    Future<void> reconnect() async {
      await coordinator.applyChange(const BackendChange.resync());
      await pumpEventQueue();
    }

    // Never synced: nothing to repair.
    await reconnect();
    expect(service.syncs, 0);

    await container.read(cloudSyncProvider.notifier).triggerSync();
    expect(service.syncs, 1);
    // Still no connection, then back, then already in step.
    await reconnect();
    expect(service.syncs, 2);
    service.result = CloudSyncResult.success();
    await reconnect();
    expect(service.syncs, 3);
    await reconnect();
    expect(service.syncs, 3);
  });
}

/// Versions and setlists pulled by a sync reach the lists without a restart.
void main() {
  recovery();
  reconnection();
  importDuringRename();
  renameThenOffline();

  test('a second rename of the same old id reloads the lists too', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final songs = InMemorySongRepository(initialSongs: const []);
    db.renamedSongIds['song_1'] = 'first';
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        songRepositoryProvider.overrideWithValue(songs),
        cloudSyncServiceProvider.overrideWithValue(_RenamingService(db)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(repertoireProvider, (_, _) {});
    expect(await container.read(repertoireProvider.future), isEmpty);
    await songs.saveSong(
      Song(
        id: 'second',
        title: 'T',
        artist: 'A',
        key: 'C',
        tempo: 90,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );

    await container.read(cloudSyncProvider.notifier).triggerSync();

    final listed = await container.read(repertoireProvider.future);
    expect([for (final s in listed) s.id], ['second']);
  });
  joinsInFlightSync();
  Song song(String id) => Song(
    id: id,
    title: 'Song $id',
    artist: 'A',
    key: 'G',
    tempo: 80,
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
  );

  test('a sync that pulled rows reloads the repertoire', () async {
    final songs = InMemorySongRepository(initialSongs: [song('a')]);
    final service = _Service(CloudSyncResult.success());
    final container = ProviderContainer(
      overrides: [
        songRepositoryProvider.overrideWithValue(songs),
        setlistRepositoryProvider.overrideWithValue(
          InMemorySetlistRepository(),
        ),
        cloudSyncServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(container.dispose);

    expect((await container.read(repertoireProvider.future)).length, 1);

    // Nothing pulled: the list is left alone.
    await songs.saveSong(song('b'));
    await container.read(cloudSyncProvider.notifier).triggerSync();
    expect(container.read(repertoireProvider).value, hasLength(1));

    service.result = CloudSyncResult.success(pulledCount: 1);
    await container.read(cloudSyncProvider.notifier).triggerSync();
    expect((await container.read(repertoireProvider.future)).length, 2);
  });
}

class _SlowService implements CloudSyncService {
  final calls = <Completer<CloudSyncResult>>[];

  @override
  bool get isSyncing => calls.isNotEmpty;

  @override
  DateTime? get lastSyncedAt => null;

  @override
  Future<CloudSyncResult> syncAll({
    String? teamId,
    void Function()? onConnected,
  }) {
    final c = Completer<CloudSyncResult>();
    calls.add(c);
    return c.future;
  }

  @override
  Future<CloudSyncResult> pushLocalChanges() => syncAll();

  @override
  Future<CloudSyncResult> pullRemoteChanges({String? teamId}) => syncAll();
}

/// Rapid taps on a "Syncing…" entry: the second trigger joins the first sync
/// instead of failing with "already active".
void joinsInFlightSync() {
  test('a trigger while a sync runs waits for the same result', () async {
    final service = _SlowService();
    final container = ProviderContainer(
      overrides: [cloudSyncServiceProvider.overrideWithValue(service)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(cloudSyncProvider.notifier);

    final first = notifier.triggerSync();
    final second = notifier.triggerSync();
    expect(service.calls, hasLength(1));
    expect(container.read(cloudSyncProvider).status, CloudSyncStatus.syncing);

    service.calls.single.complete(CloudSyncResult.success());
    expect((await first).isSuccess, isTrue);
    expect((await second).isSuccess, isTrue);
    expect(container.read(cloudSyncProvider).status, CloudSyncStatus.success);

    // Once finished, the next trigger starts a new sync.
    unawaited(notifier.triggerSync());
    expect(service.calls, hasLength(2));
  });
}
