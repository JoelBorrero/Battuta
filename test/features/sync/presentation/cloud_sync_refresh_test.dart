import 'dart:async';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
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

import '../../../support/fake_account_session.dart';

class _Service implements CloudSyncService {
  _Service(this.result);

  CloudSyncResult result;

  @override
  bool get isSyncing => false;

  @override
  DateTime? get lastSyncedAt => null;

  @override
  Future<CloudSyncResult> syncAll({String? teamId}) async => result;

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
  Future<CloudSyncResult> syncAll({String? teamId}) async {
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
  Future<CloudSyncResult> syncAll({String? teamId}) async {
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

/// Versions and setlists pulled by a sync reach the lists without a restart.
void main() {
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
  Future<CloudSyncResult> syncAll({String? teamId}) {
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
