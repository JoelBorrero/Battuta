import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/services/supabase_client_manager.dart';
import 'package:battuta/features/sync/data/supabase_cloud_sync_service.dart';
import 'package:battuta/features/sync/data/sync_context.dart';
import 'package:battuta/features/sync/domain/models/cloud_sync_result.dart';
import 'package:battuta/features/sync/domain/services/pinned_versions.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/fake_sync_backend.dart';

const _me = '11111111-1111-4111-8111-111111111111';
const _other = '22222222-2222-4222-8222-222222222222';
const _mine = 'aaaaaaaa-0000-4000-8000-000000000001';
const _theirs = 'aaaaaaaa-0000-4000-8000-000000000002';
const _score = 'bbbbbbbb-0000-4000-8000-000000000001';
const _myList = 'cccccccc-0000-4000-8000-000000000001';
const _theirList = 'cccccccc-0000-4000-8000-000000000002';
const _stamp = '2026-01-01T00:00:00.000Z';
const _missing =
    'The account was not found on the server. '
    'Nothing was removed from this device.';

void main() {
  late AppDatabase db;
  late FakeSyncBackend server;
  late SupabaseCloudSyncService service;
  late PinnedVersions pinned;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    server = FakeSyncBackend(_me);
    final client = await signedInClient(_me, server);
    addTearDown(client.dispose);
    pinned = PinnedVersions();
    service = SupabaseCloudSyncService(
      db: db,
      clientManager: SupabaseClientManager(),
      clientProvider: () => client,
      pinned: pinned,
    );
  });
  tearDown(() => db.close());

  Future<void> addSong(
    String id, {
    String? account = _me,
    String? owner = _me,
    bool dirty = false,
    bool synced = true,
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
          notes: const Value('my notes'),
          accountId: Value(account),
          ownerId: Value(owner),
          isDirty: Value(dirty),
          remoteUpdatedAt: Value(synced ? _stamp : null),
        ),
      );

  Future<void> addSetlist(String id) => db
      .into(db.setlists)
      .insert(
        SetlistsCompanion.insert(
          id: id,
          title: 'Set $id',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          accountId: const Value(_me),
          remoteUpdatedAt: const Value(_stamp),
        ),
      );

  /// A synced song with its score and a setlist, on the device and (with
  /// [onServer]) on the server.
  Future<void> addSynced({bool onServer = true}) async {
    await addSong(_mine);
    await db
        .into(db.scores)
        .insert(
          ScoresCompanion.insert(
            id: _score,
            songId: const Value(_mine),
            title: 'Score',
            timeSignatureJson: '{}',
            keySignature: 'C',
            tempo: 100,
            sectionsJson: '[]',
            updatedAt: DateTime(2026),
            remoteUpdatedAt: const Value(_stamp),
          ),
        );
    await addSetlist(_myList);
    if (!onServer) return;
    server.tables['song_versions'] = [
      {
        'id': _mine,
        'owner_id': _me,
        'song_id': 'dddddddd-0000-4000-8000-000000000001',
        'updated_at': _stamp,
      },
    ];
    server.tables['scores'] = [
      {
        'id': _score,
        'version_id': _mine,
        'updated_at': _stamp,
        'deleted_at': null,
      },
    ];
    server.tables['setlists'] = [
      {'id': _myList, 'updated_at': _stamp},
    ];
  }

  /// Every song, score and setlist row.
  Future<List<Object>> rows() async => [
    ...await (db.select(
      db.songs,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get(),
    ...await db.select(db.scores).get(),
    ...await (db.select(
      db.setlists,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get(),
  ];

  group('a gone account', () {
    /// Synced, unsent and never claimed data.
    Future<void> addEverything() async {
      await addSynced(onServer: false);
      await addSong('local', account: null, owner: null, synced: false);
      await addSong(_theirs, owner: _other);
      await db
          .into(db.songs)
          .insert(
            (await (db.select(
                  db.songs,
                )..where((t) => t.id.equals(_theirs))).getSingle())
                .toCompanion(true)
                .copyWith(
                  id: const Value('dirty'),
                  ownerId: const Value(_me),
                  isDirty: const Value(true),
                  remoteUpdatedAt: const Value(null),
                ),
          );
    }

    test('launch and "Sync now" remove, claim and send nothing', () async {
      await addEverything();
      server.vanish();
      final before = await rows();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          cloudSyncServiceProvider.overrideWithValue(service),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(cloudSyncProvider.notifier);

      for (var run = 0; run < 2; run++) {
        final result = await notifier.triggerSync();

        expect(await rows(), before);
        expect(server.writes, isEmpty);
        expect(result.isSuccess, isFalse);
        expect(result.isOffline, isFalse);
        final state = container.read(cloudSyncProvider);
        expect(state.status, CloudSyncStatus.error);
        expect(state.errorMessage, _missing);
      }
    });

    test('a pull alone removes nothing', () async {
      await addEverything();
      server.vanish();
      final before = await rows();

      final result = await service.pullRemoteChanges();

      expect(await rows(), before);
      expect(result.errorMessage, _missing);
    });

    test('vanishing between the push and the pull removes nothing', () async {
      await addSynced();
      await (db.update(db.songs))
          .write(const SongsCompanion(isDirty: Value(true)));
      server.onRequest = (method, name, url) {
        if (name == 'my_organizations') server.vanish();
      };

      final result = await service.syncAll();

      expect(server.writes, ['PATCH song_versions']); // it did push
      expect(await db.select(db.songs).get(), hasLength(1));
      expect(await db.select(db.scores).get(), hasLength(1));
      expect(await db.select(db.setlists).get(), hasLength(1));
      expect(result.errorMessage, _missing);
    });

    // One case per removal: everything before that list is in order.
    for (final list in ['song_versions', 'scores', 'setlists']) {
      test('vanishing as $list is listed removes nothing', () async {
        await addSynced();
        final before = await rows();
        server.onRequest = (method, name, url) {
          if (name == list) server.vanish();
        };

        final result = await service.syncAll();

        expect(await rows(), before);
        expect(result.errorMessage, _missing);
      });

      test('deactivated as $list is listed removes nothing', () async {
        await addSynced();
        final before = await rows();
        server.onRequest = (method, name, url) {
          if (name != list) return;
          server.profile = {'id': _me, 'deactivated_at': _stamp};
          server.tables.remove(list);
        };

        final result = await service.syncAll();

        expect(await rows(), before);
        expect(result.errorMessage, 'Sync failed: account_deactivated');
      });

      test('a profile that cannot be read before removing from $list '
          'removes nothing', () async {
        await addSynced();
        final before = await rows();
        server.onRequest = (method, name, url) {
          if (name != list) return;
          server.profileError = 500;
          server.tables.remove(list);
        };

        final result = await service.syncAll();

        expect(await rows(), before);
        expect(result.isSuccess, isFalse);
      });
    }
  });

  group('SyncContext', () {
    Future<SyncContext> context(String? Function() current) async {
      final client = await signedInClient(_me, server);
      addTearDown(client.dispose);
      return SyncContext(
        db: db,
        client: client,
        accountId: _me,
        currentAccount: current,
      );
    }

    test('an account that changes while its profile is read is stale, not '
        'missing', () async {
      var account = _me;
      final ctx = await context(() => account);
      server.onRequest = (_, _, _) {
        account = _other;
        server.vanish();
      };
      await expectLater(
        ctx.ensureAccount(),
        throwsA(isA<StaleAccountException>()),
      );
    });

    test('a missing account stops the run, not just one row', () async {
      final ctx = await context(() => _me);
      server.vanish();
      await expectLater(
        ctx.guardRow('row', ctx.ensureAccount),
        throwsA(isA<AccountMissingException>()),
      );
      expect(ctx.errors, isEmpty);
    });
  });

  test('a deactivated account keeps the songs and setlists of others, and '
      'claims and sends nothing', () async {
    await addSynced();
    await addSong(_theirs, owner: _other);
    await addSetlist(_theirList);
    await addSong('local', account: null, owner: null, synced: false);
    await (db.update(db.songs)..where((t) => t.id.equals(_mine))).write(
      const SongsCompanion(isDirty: Value(true)),
    );
    server.profile = {'id': _me, 'deactivated_at': _stamp};
    final before = await rows();

    final result = await service.syncAll();

    expect(await rows(), before);
    expect(server.writes, isEmpty);
    expect(result.errorMessage, 'Sync failed: account_deactivated');
  });

  test('a profile that cannot be read: an error, nothing claimed, sent or '
      'removed', () async {
    await addSynced(onServer: false);
    await addSong('local', account: null, owner: null, synced: false);
    server.profileError = 500;
    final before = await rows();

    final result = await service.syncAll();

    expect(await rows(), before);
    expect(server.writes, isEmpty);
    expect(result.isSuccess, isFalse);
    expect(result.errorMessage, startsWith('Sync failed'));
  });

  /// Runs [change] while the second profile read is in flight: the check
  /// made before a removal, when nothing had to be downloaded.
  void duringRemovalCheck(Future<void> Function() change) {
    var reads = 0;
    server.onRequest = (method, name, url) async {
      if (name == 'profiles' && ++reads == 2) await change();
    };
  }

  group('a change made while a removal is being checked is kept', () {
    const deleted = 'aaaaaaaa-0000-4000-8000-000000000003';
    const edited = 'aaaaaaaa-0000-4000-8000-000000000004';

    Future<List<String>> songIds() async => [
      for (final row in await (db.select(
        db.songs,
      )..orderBy([(t) => OrderingTerm.asc(t.id)])).get())
        row.id,
    ];

    test('an edited song stays, the others are still removed', () async {
      await addSynced();
      await addSong(deleted);
      await addSong(edited);
      duringRemovalCheck(
        () => (db.update(db.songs)..where((t) => t.id.equals(edited))).write(
          const SongsCompanion(
            notes: Value('typed meanwhile'),
            isDirty: Value(true),
          ),
        ),
      );

      final result = await service.syncAll();

      expect(await songIds(), [_mine, edited]);
      final row = await (db.select(
        db.songs,
      )..where((t) => t.id.equals(edited))).getSingle();
      expect(row.notes, 'typed meanwhile');
      expect(result.isSuccess, isTrue);
      expect(result.pulledCount, 1);
    });

    test('a version opened meanwhile stays under its viewer', () async {
      await addSynced();
      await addSong(deleted);
      duringRemovalCheck(() async => pinned.pin(deleted));

      final result = await service.syncAll();

      expect(await songIds(), [_mine, deleted]);
      expect(result.pulledCount, 0);
    });

    test('an edited score stays', () async {
      await addSynced();
      server.tables['scores']!.single['deleted_at'] = _stamp;
      duringRemovalCheck(
        () => db
            .update(db.scores)
            .write(const ScoresCompanion(isDirty: Value(true))),
      );

      final result = await service.syncAll();

      expect(await db.select(db.scores).get(), hasLength(1));
      expect(result.pulledCount, 0);
    });

    test('an edited setlist stays', () async {
      await addSynced();
      server.tables.remove('setlists');
      duringRemovalCheck(
        () => db
            .update(db.setlists)
            .write(
              const SetlistsCompanion(
                title: Value('renamed meanwhile'),
                isDirty: Value(true),
              ),
            ),
      );

      final result = await service.syncAll();

      expect(
        (await db.select(db.setlists).getSingle()).title,
        'renamed meanwhile',
      );
      expect(result.pulledCount, 0);
    });
  });

  group('rows edited elsewhere', () {
    const newer = '2026-02-01T00:00:00.000Z';
    const entries =
        '[{"id":"item","songId":"","orderIndex":0,"notes":"capo 2"}]';
    const shares = '["org"]';

    Future<void> addChanged() async {
      await addSynced();
      await db
          .update(db.setlists)
          .write(const SetlistsCompanion(itemsJson: Value(entries)));
      await db
          .update(db.songs)
          .write(
            const SongsCompanion(
              visibility: Value('organizations'),
              sharedOrganizationIdsJson: Value(shares),
            ),
          );
    }

    void changeSetlist() => server.tables['setlists'] = [
      {
        'id': _myList,
        'title': 'Renamed',
        'updated_at': newer,
        'setlist_items': [
          {'id': 'item', 'position': 0, 'title_snapshot': 'Old', 'notes': 'x'},
        ],
      },
    ];

    void changeVersion() => server.tables['song_versions'] = [
      {
        'id': _mine,
        'owner_id': _me,
        'visibility': 'organizations',
        'updated_at': newer,
        'version_shares': [
          {'organization_id': 'org'},
        ],
      },
    ];

    void deactivateAsFullRowsAreAsked(String table, String embedded) {
      server.onRequest = (method, name, url) {
        if (name == table &&
            url.queryParameters['select']!.contains(embedded)) {
          server.profile = {'id': _me, 'deactivated_at': _stamp};
        }
      };
    }

    test('an account deactivated before the full setlists answer keeps the '
        'entries', () async {
      await addChanged();
      changeSetlist();
      deactivateAsFullRowsAreAsked('setlists', 'setlist_items');
      final before = await rows();

      final result = await service.syncAll();

      expect(await rows(), before);
      expect(result.errorMessage, 'Sync failed: account_deactivated');
    });

    test('an account deactivated before the full versions answer keeps the '
        'shares', () async {
      await addChanged();
      changeVersion();
      deactivateAsFullRowsAreAsked('song_versions', 'version_shares');
      final before = await rows();

      final result = await service.syncAll();

      expect(await rows(), before);
      expect(result.errorMessage, 'Sync failed: account_deactivated');
    });

    test(
      'an account deactivated as a share is sent keeps the shares',
      () async {
        await addChanged();
        await db
            .update(db.songs)
            .write(
              const SongsCompanion(
                isDirty: Value(true),
                sharingDirty: Value(true),
              ),
            );
        server.onRequest = (method, name, url) {
          if (method == 'POST' && name == 'version_shares') {
            server.profile = {'id': _me, 'deactivated_at': _stamp};
          }
        };
        final before = await rows();

        final result = await service.syncAll();

        expect(await rows(), before);
        expect(result.errorMessage, 'Sync failed: account_deactivated');
      },
    );

    test('a normal account gets them', () async {
      await addChanged();
      changeSetlist();
      changeVersion();

      final result = await service.syncAll();

      expect(result.isSuccess, isTrue);
      final setlist = await db.select(db.setlists).getSingle();
      expect(setlist.title, 'Renamed');
      expect(setlist.itemsJson, contains('"notes":"x"'));
      expect((await db.select(db.songs).getSingle()).remoteUpdatedAt, newer);
      // At the start, then one per chunk of full rows.
      expect(server.profileReads, 3);
    });
  });

  test(
    'an account deactivated as a rename is sent keeps the new title',
    () async {
      const work = 'dddddddd-0000-4000-8000-000000000001';
      await addSynced();
      await db
          .update(db.songs)
          .write(
            const SongsCompanion(
              title: Value('New title'),
              songWorkId: Value(work),
              isDirty: Value(true),
            ),
          );
      server.tables['songs'] = [
        {'id': work, 'title': 'Old title', 'artist': 'a', 'created_by': _me},
      ];
      server.onRequest = (method, name, url) {
        if (method != 'GET') {
          server.profile = {'id': _me, 'deactivated_at': _stamp};
        }
      };

      final result = await service.syncAll();

      expect((await db.select(db.songs).getSingle()).title, 'New title');
      expect(result.errorMessage, 'Sync failed: account_deactivated');
    },
  );

  test('sharing changed while a refused share is looked up stays', () async {
    await addSynced();
    await db
        .update(db.songs)
        .write(
          const SongsCompanion(
            visibility: Value('organizations'),
            sharedOrganizationIdsJson: Value('["org"]'),
            isDirty: Value(true),
            sharingDirty: Value(true),
          ),
        );
    server.refusedInserts.add('version_shares');
    server.onRequest = (method, name, url) async {
      if (url.queryParameters['select']?.startsWith('label') ?? false) {
        await db
            .update(db.songs)
            .write(const SongsCompanion(label: Value('changed meanwhile')));
      }
    };

    await service.syncAll();

    final song = await db.select(db.songs).getSingle();
    expect(song.label, 'changed meanwhile');
    expect(song.visibility, 'organizations');
    expect(song.sharingDirty, isTrue);
  });

  group('a normal account', () {
    test('removes what was deleted elsewhere, asking for the profile before '
        'each removal', () async {
      // The song stays; its score and the setlist were deleted elsewhere.
      await addSynced();
      const deleted = 'aaaaaaaa-0000-4000-8000-000000000003';
      await addSong(deleted);
      server.tables['scores']!.single['deleted_at'] = _stamp;
      server.tables.remove('setlists');

      final result = await service.syncAll();

      expect(result.isSuccess, isTrue);
      expect((await db.select(db.songs).getSingle()).id, _mine);
      expect(await db.select(db.scores).get(), isEmpty);
      expect(await db.select(db.setlists).get(), isEmpty);
      // At the start, then one per removal.
      expect(server.profileReads, 4);
    });

    test('with nothing to remove reads the profile once', () async {
      await addSynced();
      final before = await rows();

      final CloudSyncResult result = await service.syncAll();

      expect(result.isSuccess, isTrue);
      expect(await rows(), before);
      expect(server.profileReads, 1);
    });
  });
}
