import 'dart:convert';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/score/data/repositories/drift_score_repository.dart';
import 'package:battuta/features/sync/data/local_data_claim.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/fake_account_session.dart';

const _uuid = '3f2b8c4e-1a2b-4c3d-8e9f-0a1b2c3d4e5f';

/// Runs [onCommit] in place of the commit, which it may send or not.
class _Commits extends QueryInterceptor {
  Future<void> Function(Future<void> Function() send)? onCommit;

  @override
  Future<void> commitTransaction(TransactionExecutor inner) {
    final hook = onCommit;
    onCommit = null;
    Future<void> send() => super.commitTransaction(inner);
    return hook == null ? send() : hook(send);
  }
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> song(
    String id, {
    String? account,
    String? owner,
    String? remote,
  }) => db
      .into(db.songs)
      .insert(
        SongsCompanion.insert(
          id: id,
          title: id,
          artist: 'a',
          key: 'C',
          tempo: 100,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          accountId: Value(account),
          ownerId: Value(owner),
          remoteUpdatedAt: Value(remote),
        ),
      );

  Future<void> setlist(String id, String itemsJson, {String? account}) => db
      .into(db.setlists)
      .insert(
        SetlistsCompanion.insert(
          id: id,
          title: id,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
          itemsJson: Value(itemsJson),
          accountId: Value(account),
        ),
      );

  group('renamed song ids', () {
    test('are kept for the screens that still hold the old one', () async {
      await song('song_1', account: 'u1', owner: 'u1');
      await migrateLegacySongIds(db, 'u1');

      final newId = (await db.select(db.songs).getSingle()).id;
      expect(db.renamedSongIds, {'song_1': newId});
      expect(await db.currentSongId('song_1'), newId);
      expect(await db.currentSongId('other'), 'other');
    });

    test('a rename that fails keeps none', () async {
      await song('song_1', account: 'u1', owner: 'u1');
      await setlist('list_a', 'not json: song_1', account: 'u1');

      await expectLater(migrateLegacySongIds(db, 'u1'), throwsFormatException);

      expect(db.renamedSongIds, isEmpty);
      expect((await db.select(db.songs).getSingle()).id, 'song_1');
    });

    group('around the commit', () {
      late _Commits commits;

      setUp(() async {
        await db.close();
        commits = _Commits();
        db = AppDatabase(NativeDatabase.memory().interceptWith(commits));
        await song('song_1', account: 'u1', owner: 'u1');
      });

      test('the ids are there as soon as it is done', () async {
        var known = 0;
        commits.onCommit = (send) async {
          await send();
          known = db.renamedSongIds.length;
        };
        await migrateLegacySongIds(db, 'u1');
        expect(known, 1);
      });

      test('a commit that fails keeps none', () async {
        commits.onCommit = (_) async => throw StateError('disk full');
        await expectLater(migrateLegacySongIds(db, 'u1'), throwsStateError);
        expect(db.renamedSongIds, isEmpty);
      });
    });

    test('a save made while the rename runs reaches the new id', () async {
      await song('song_1', account: 'u1', owner: 'u1');
      final repository = DriftSongRepository(
        db,
        session: FakeAccountSession()..signInAs('u1'),
      );
      final held = (await repository.getSongById('song_1'))
          .getOrElse((f) => fail(f.message));

      final renaming = migrateLegacySongIds(db, 'u1');
      final saving = repository.saveSong(held.copyWith(title: 'Edited'));
      await renaming;
      await saving;

      final only = (await db.select(db.songs).get()).single;
      expect((only.id, only.title), (db.renamedSongIds['song_1'], 'Edited'));
    });
  });

  group('claimLocalData', () {
    test(
      'claims local-mode songs as private "Original" versions to upload',
      () async {
        await song('song_1');
        await song('song_2');
        final result = await claimLocalData(db, 'u1');
        expect(result.songs, 2);
        final rows = await db.select(db.songs).get();
        for (final row in rows) {
          expect(row.accountId, 'u1');
          expect(row.ownerId, 'u1');
          expect(row.visibility, 'private');
          expect(row.label, 'Original');
          expect(row.isDirty, isTrue);
        }
      },
    );

    test('never claims bundled samples', () async {
      await song('seed-way-maker');
      await setlist('seed-setlist-sunday', '[]');
      final result = await claimLocalData(db, 'u1');
      expect(result.songs, 0);
      expect(result.setlists, 0);
      expect((await db.select(db.songs).getSingle()).accountId, isNull);
      expect((await db.select(db.setlists).getSingle()).accountId, isNull);
    });

    test('does not take rows another account already claimed', () async {
      await song('song_a', account: 'u1', owner: 'u1');
      await song('song_b');
      await setlist('list_a', '[]', account: 'u1');
      final result = await claimLocalData(db, 'u2');
      expect(result.songs, 1);
      expect(result.setlists, 0);
      final byId = {for (final s in await db.select(db.songs).get()) s.id: s};
      expect(byId['song_a']!.ownerId, 'u1');
      expect(byId['song_b']!.ownerId, 'u2');
      expect((await db.select(db.setlists).getSingle()).accountId, 'u1');
    });

    test('claims local setlists as personal ones', () async {
      await setlist('setlist_1', '[]');
      final result = await claimLocalData(db, 'u1');
      expect(result.setlists, 1);
      final row = await db.select(db.setlists).getSingle();
      expect(row.accountId, 'u1');
      expect(row.organizationId, isNull);
      expect(row.isDirty, isTrue);
    });
  });

  group('migrateLegacySongIds', () {
    test(
      'renames unsynced legacy ids and follows scores and setlist entries',
      () async {
        await song('song_1700000000000', account: 'u1', owner: 'u1');
        await song(_uuid, account: 'u1', owner: 'u1');
        await song('song_synced', account: 'u1', owner: 'u1', remote: 'A');
        await db
            .into(db.scores)
            .insert(
              ScoresCompanion.insert(
                id: 's1',
                songId: const Value('song_1700000000000'),
                title: 'c',
                timeSignatureJson: '{}',
                keySignature: 'C',
                tempo: 100,
                sectionsJson: '[]',
                updatedAt: DateTime(2026),
              ),
            );
        await setlist(
          'list',
          jsonEncode([
            {'id': 'i1', 'songId': 'song_1700000000000', 'orderIndex': 0},
            {'id': 'i2', 'songId': 'seed-x', 'orderIndex': 1},
          ]),
          account: 'u1',
        );

        expect(await migrateLegacySongIds(db, 'u1'), 1);

        final ids = (await db.select(db.songs).get()).map((s) => s.id).toSet();
        expect(ids, contains(_uuid));
        expect(ids, contains('song_synced'));
        expect(ids, isNot(contains('song_1700000000000')));
        final newId = ids.firstWhere((i) => i != _uuid && i != 'song_synced');
        expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(newId), isTrue);

        expect((await db.select(db.scores).getSingle()).songId, newId);
        final items = jsonDecode(
          (await db.select(db.setlists).getSingle()).itemsJson,
        ) as List;
        expect(items[0]['songId'], newId);
        expect(items[1]['songId'], 'seed-x');
        expect((await db.select(db.setlists).getSingle()).isDirty, isTrue);
      },
    );

    test('is a no-op when nothing is legacy', () async {
      await song(_uuid, account: 'u1', owner: 'u1');
      expect(await migrateLegacySongIds(db, 'u1'), 0);
    });

    test('leaves other accounts and unclaimed rows alone', () async {
      await song('song_other', account: 'u2', owner: 'u2');
      await song('song_unclaimed');
      expect(await migrateLegacySongIds(db, 'u1'), 0);
    });
  });

  group('migrateScoreId', () {
    const version = 'aaaaaaaa-0000-4000-8000-000000000001';
    const random = 'bbbbbbbb-0000-4000-8000-000000000002';

    Future<void> score(
      String id, {
      String songId = version,
      String events = 'e1',
      String? stamp,
    }) => db
        .into(db.scores)
        .insert(
          ScoresCompanion.insert(
            id: id,
            songId: Value(songId),
            title: 't',
            timeSignatureJson: '{}',
            keySignature: 'C',
            tempo: 100,
            sectionsJson: jsonEncode([
              {
                'measures': [
                  {
                    'events': [events],
                  },
                ],
              },
            ]),
            updatedAt: DateTime(2026),
            isDirty: const Value(true),
            remoteUpdatedAt: Value(stamp),
          ),
        );

    Future<List<String>> ids() async =>
        [for (final s in await db.select(db.scores).get()) s.id]..sort();

    test('gives a row that was never sent the first-notes id of its version, '
        'whatever id it had', () async {
      await score(random);

      expect(await migrateScoreId(db, random), firstNotesId(version));
      expect(await ids(), [firstNotesId(version)]);
    });

    test('changes nothing but the id', () async {
      await score(random);
      await db
          .update(db.scores)
          .write(const ScoresCompanion(editedAtMs: Value(1234)));
      final before = await db.select(db.scores).getSingle();

      await migrateScoreId(db, random);

      expect(
        await db.select(db.scores).getSingle(),
        before.copyWith(id: firstNotesId(version)),
      );
    });

    test('leaves a row the backend knows', () async {
      await score(random, stamp: '2026-01-01T00:00:00.000Z');

      expect(await migrateScoreId(db, random), random);
      expect(await ids(), [random]);
    });

    test('drops a second row with the same notes', () async {
      await score(firstNotesId(version));
      await score(random);

      expect(await migrateScoreId(db, random), isNull);
      expect(await ids(), [firstNotesId(version)]);
    });

    test('keeps a second row with other notes, unsent', () async {
      await score(firstNotesId(version));
      await score(random, events: 'e2');

      expect(await migrateScoreId(db, random), isNull);
      expect(await ids(), [firstNotesId(version), random]..sort());
    });

    test('never takes the id from another song', () async {
      await score(firstNotesId(version), songId: 'other');
      await score(random);

      expect(await migrateScoreId(db, random), random);
      expect(await ids(), [firstNotesId(version), random]..sort());
    });
  });

  group('migrateSetlistIds', () {
    test('gives a never-synced setlist and its entries UUIDs', () async {
      await setlist(
        'setlist_1700',
        jsonEncode([
          {'id': 'item_1_0', 'songId': 'a', 'orderIndex': 0},
          {'id': _uuid, 'songId': 'b', 'orderIndex': 1},
        ]),
        account: 'u1',
      );
      final row = await db.select(db.setlists).getSingle();
      final migrated = await migrateSetlistIds(db, row);
      expect(migrated.id, isNot('setlist_1700'));
      final stored = await db.select(db.setlists).getSingle();
      expect(stored.id, migrated.id);
      final items = jsonDecode(stored.itemsJson) as List;
      expect(items[0]['id'], isNot('item_1_0'));
      expect(items[1]['id'], _uuid);
    });

    test('a synced setlist keeps its id but its entries get UUIDs', () async {
      await setlist(
        'setlist_synced',
        jsonEncode([
          {'id': 'item_9', 'songId': 'a', 'orderIndex': 0},
        ]),
        account: 'u1',
      );
      await (db.update(db.setlists))
          .write(const SetlistsCompanion(remoteUpdatedAt: Value('A')));
      final row = await db.select(db.setlists).getSingle();
      final migrated = await migrateSetlistIds(db, row);
      expect(migrated.id, 'setlist_synced');
      final items = jsonDecode(migrated.itemsJson) as List;
      expect(items.single['id'], isNot('item_9'));
    });

    test('already compliant rows are untouched', () async {
      await setlist(
        _uuid,
        jsonEncode([
          {'id': _uuid, 'songId': 'a', 'orderIndex': 0},
        ]),
        account: 'u1',
      );
      final row = await db.select(db.setlists).getSingle();
      final migrated = await migrateSetlistIds(db, row);
      expect(migrated.id, _uuid);
      expect(migrated.itemsJson, row.itemsJson);
    });
  });
}
