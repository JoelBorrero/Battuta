/// Setlist entries never lose their song: real repositories and the real sync
/// service on an in-memory backend that keeps the server's rules, one database
/// per device. Every test also checks that no request empties a link.
library;

import 'dart:convert';
import 'dart:math';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/services/supabase_client_manager.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_setlist_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/setlist_row_mapper.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/sync/data/supabase_cloud_sync_service.dart';
import 'package:battuta/features/sync/domain/models/cloud_sync_result.dart';
import 'package:battuta/features/sync/domain/services/sync_policy.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../support/fake_account_session.dart';
import '../../../support/fake_song_backend.dart';
import '../../../support/fake_sync_backend.dart' show signedInClient;

const _ana = '11111111-1111-4111-8111-111111111111';
const _ben = '22222222-2222-4222-8222-222222222222';
const _org = '33333333-3333-4333-8333-333333333333';
const _s1 = 'aaaaaaaa-0000-4000-8000-000000000001';
const _s2 = 'aaaaaaaa-0000-4000-8000-000000000002';
const _s3 = 'aaaaaaaa-0000-4000-8000-000000000003';
const _list = 'cccccccc-0000-4000-8000-000000000001';
const _sample = 'seed-way-maker';

/// Seeds of the randomized test. Raise it for a sweep by hand.
const _seeds = 20;

/// Actions per seed.
const _steps = 45;

String _entry(int n) =>
    'dddddddd-0000-4000-8000-${n.toString().padLeft(12, '0')}';

String? _org0(bool band) => band ? _org : null;

/// Edit times of the tests: each later than the one before.
int _clock = 0;
DateTime _tick() => DateTime(2026, 6, 1).add(Duration(seconds: ++_clock));

/// The backend of a test, with what no request may do.
class Cloud {
  Cloud() {
    backend.orgs[_ana] = [_org];
    backend.orgs[_ben] = [_org];
    backend.before = (request) async {
      note();
      _check(request);
      await during?.call(request);
    };
  }

  final backend = FakeSongBackend();

  /// What a test does before a request is applied.
  Future<void> Function(BackendRequest request)? during;

  /// Requests that would have emptied a link.
  final List<String> emptied = [];

  /// Entries that were without a link at some point, in the cloud or on a
  /// device.
  final Set<String> unlinked = {};

  /// Pairs of entries of one setlist that the cloud has had linked to one
  /// version at the same time.
  final Set<(String, String)> doubled = {};

  /// Repairs that gave an entry a song another entry of its setlist had.
  final List<String> repairedTwice = [];

  /// How many links repairs have asked to fill.
  int repairs = 0;

  void note() {
    for (final a in items) {
      if (a['version_id'] == null) {
        unlinked.add(a['id'] as String);
        continue;
      }
      for (final b in items) {
        if (a != b &&
            a['setlist_id'] == b['setlist_id'] &&
            a['version_id'] == b['version_id']) {
          doubled.add((a['id'] as String, b['id'] as String));
        }
      }
    }
  }

  List<Map<String, dynamic>> get items => backend.rows('setlist_items');

  Map<String, dynamic>? item(String id) =>
      items.where((i) => i['id'] == id).firstOrNull;

  String? link(String id) => item(id)?['version_id'] as String?;

  Map<String, String?> get links => {
    for (final i in items) i['id'] as String: i['version_id'] as String?,
  };

  /// What an app from before this change does: it empties a link and the
  /// setlist gets a new stamp.
  void oldAppEmpties(String entryId) {
    final row = item(entryId)!;
    backend.touch(row, {'version_id': null});
    backend.touch(
      backend.rows('setlists').firstWhere((s) => s['id'] == row['setlist_id']),
      const {},
    );
  }

  /// The owner makes a version public or private.
  void show(String versionId, {required bool public}) => backend.touch(
    backend.version(versionId)!,
    {'visibility': public ? 'public' : 'private'},
  );

  bool _sees(String user, String versionId) {
    final version = backend.version(versionId);
    return version != null &&
        (version['owner_id'] == user ||
            version['visibility'] == 'public' ||
            backend
                .rows('organization_repertoire')
                .any(
                  (r) =>
                      r['version_id'] == versionId &&
                      (backend.orgs[user] ?? const []).contains(
                        r['organization_id'],
                      ),
                ));
  }

  /// The only update of an entry the app sends is a repair.
  void _checkRepair(BackendRequest request) {
    final versionId = (request.body! as Map)['version_id'];
    final id = request.url.queryParameters['id']?.replaceFirst('eq.', '');
    final row = item('$id');
    if (versionId == null || row == null || row['version_id'] != null) return;
    repairs++;
    for (final other in items) {
      if (other['setlist_id'] == row['setlist_id'] &&
          other['version_id'] == versionId) {
        repairedTwice.add('$id repeats ${other['id']}');
      }
    }
  }

  /// The one allowed empty link: a personal entry whose song the writer no
  /// longer sees.
  void _check(BackendRequest request) {
    if (request.table != 'setlist_items') return;
    if (request.method == 'PATCH') _checkRepair(request);
    if (request.method != 'POST' && request.method != 'PATCH') return;
    final body = request.body!;
    final columns = request.url.queryParameters['columns'];
    for (final raw in body is List ? body : [body]) {
      final row = raw as Map;
      final named =
          row.containsKey('version_id') ||
          (columns?.contains('"version_id"') ?? false);
      if (!named || row['version_id'] != null) continue;
      final ids = request.method == 'POST'
          ? [row['id']]
          : [request.url.queryParameters['id']?.replaceFirst('eq.', '')];
      for (final id in ids) {
        final stored = item('$id');
        final link = stored?['version_id'] as String?;
        if (link == null) continue;
        if (stored!['organization_id'] == null && !_sees(request.user, link)) {
          continue;
        }
        emptied.add('${request.method} $id lost $link');
      }
    }
  }
}

/// One installation of the app.
class Device {
  Device._(this.cloud, this.name);

  static Future<Device> start(
    Cloud cloud,
    String name, {
    String user = _ana,
  }) async {
    final device = Device._(cloud, name);
    device.db = AppDatabase(NativeDatabase.memory());
    device.session = FakeAccountSession();
    device.songs = DriftSongRepository(device.db, session: device.session);
    device.setlists = DriftSetlistRepository(
      device.db,
      session: device.session,
      canAdministerOrganization: (_) => true,
    );
    device.service = SupabaseCloudSyncService(
      db: device.db,
      clientManager: SupabaseClientManager(),
      clientProvider: () => device.client,
    );
    addTearDown(device.db.close);
    await device.signIn(user);
    return device;
  }

  final Cloud cloud;
  final String name;
  late final AppDatabase db;
  late final FakeAccountSession session;
  late final DriftSongRepository songs;
  late final DriftSetlistRepository setlists;
  late final SupabaseCloudSyncService service;
  final Map<String, SupabaseClient> _clients = {};
  SupabaseClient? client;
  String? user;

  Future<void> signIn(String account) async {
    var signedIn = _clients[account];
    if (signedIn == null) {
      signedIn = await signedInClient(account, cloud.backend);
      addTearDown(signedIn.dispose);
      _clients[account] = signedIn;
    }
    client = signedIn;
    user = account;
    session.signInAs(account);
  }

  /// What the app does on sign-out.
  Future<void> signOut() async {
    client = null;
    user = null;
    session.signInAs(null);
    await OrganizationsLocalCache(db).clearAllExcept(null);
  }

  Future<void> switchTo(String account) async {
    await signOut();
    await signIn(account);
  }

  Future<CloudSyncResult> trySync() => service.syncAll();

  Future<CloudSyncResult> sync() async {
    final result = await trySync();
    expect(result.isSuccess, isTrue, reason: '$name: ${result.errorMessage}');
    return result;
  }

  // ---- Songs ---------------------------------------------------------------

  Future<void> addSong(String id, {String? title}) async {
    final time = _tick();
    final saved = await songs.saveSong(
      Song(
        id: id,
        title: title ?? 'Song $id',
        artist: 'A',
        key: 'C',
        tempo: 100,
        createdAt: time,
        updatedAt: time,
      ),
    );
    expect(saved.isRight(), isTrue, reason: '$saved');
    await _stampSong(id, time);
  }

  /// Whether the signed-in account has the song here.
  Future<bool> has(String id) async => (await songs.getSongById(id)).isRight();

  Future<void> editSong(String id, String key) async {
    final song = (await songs.getSongById(id)).getOrElse((f) => fail('$f'));
    final time = _tick();
    final saved = await songs.saveSong(
      song.copyWith(key: key, updatedAt: time),
    );
    if (saved.isRight()) await _stampSong(id, time);
  }

  Future<void> renameSong(String id, String title) async {
    final song = (await songs.getSongById(id)).getOrElse((f) => fail('$f'));
    final time = _tick();
    final saved = await songs.saveSong(
      song.copyWith(title: title, updatedAt: time),
    );
    expect(saved.isRight(), isTrue, reason: '$saved');
    await _stampSong(id, time);
  }

  Future<void> deleteSong(String id) async {
    final time = _tick();
    final deleted = await songs.deleteSong(id);
    if (deleted.isLeft()) return;
    await (db.update(db.songs)
          ..where((t) => t.id.equals(id) & t.deletedAt.isNotNull()))
        .write(SongsCompanion(deletedAt: Value(time)));
  }

  Future<void> _stampSong(String id, DateTime time) =>
      (db.update(db.songs)..where((t) => t.id.equals(id))).write(
        SongsCompanion(editedAtMs: Value(time.millisecondsSinceEpoch)),
      );

  // ---- Setlists ------------------------------------------------------------

  Future<Setlist> setlist([String id = _list]) async =>
      (await setlists.getSetlistById(id)).getOrElse((f) => fail('$name: $f'));

  /// The song of each entry.
  Future<List<String>> songsOf([String id = _list]) async => [
    for (final item in (await setlist(id)).items) item.songId,
  ];

  Future<void> save(Setlist setlist) async {
    final time = _tick();
    final saved = await setlists.saveSetlist(
      setlist.copyWith(
        items: [
          for (var i = 0; i < setlist.items.length; i++)
            setlist.items[i].copyWith(orderIndex: i),
        ],
        updatedAt: time,
      ),
    );
    expect(saved.isRight(), isTrue, reason: '$saved');
    await (db.update(db.setlists)..where((t) => t.id.equals(setlist.id))).write(
      SetlistsCompanion(editedAtMs: Value(time.millisecondsSinceEpoch)),
    );
  }

  /// A new setlist with one entry per song, numbered from [first].
  Future<void> make(
    List<String> songIds, {
    bool band = false,
    String id = _list,
    int first = 1,
  }) => save(
    Setlist(
      id: id,
      title: 'Gig',
      organizationId: _org0(band),
      items: [
        for (var i = 0; i < songIds.length; i++)
          SetlistItem(id: _entry(first + i), songId: songIds[i], orderIndex: i),
      ],
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
  );

  Future<void> rename(String title, [String id = _list]) async =>
      save((await setlist(id)).copyWith(title: title));

  Future<void> setItems(
    List<SetlistItem> Function(List<SetlistItem> items) change, [
    String id = _list,
  ]) async {
    final old = await setlist(id);
    await save(old.copyWith(items: change(old.items)));
  }

  /// What the previous app version left behind: an entry without its song, in
  /// a copy that looks synced.
  Future<void> forgetSong(
    String entryId, {
    String id = _list,
    bool dirty = false,
  }) async {
    final row = await (db.select(
      db.setlists,
    )..where((t) => t.id.equals(id))).getSingle();
    final items = [
      for (final i in setlistFromRow(row).items)
        i.id == entryId ? i.copyWith(songId: '') : i,
    ];
    await (db.update(db.setlists)..where((t) => t.id.equals(id))).write(
      SetlistsCompanion(
        itemsJson: Value(jsonEncode([for (final i in items) i.toJson()])),
        isDirty: Value(dirty),
      ),
    );
  }
}

/// Ana's phone and the iPad she shares with Ben, with [songs] of hers synced,
/// in the repertoire, and on both.
Future<(Cloud, Device, Device)> _band([
  List<String> songs = const [_s1],
]) async {
  final cloud = Cloud();
  final phone = await Device.start(cloud, 'phone');
  final ipad = await Device.start(cloud, 'ipad');
  for (final id in songs) {
    await phone.addSong(id);
  }
  await phone.sync();
  for (final id in songs) {
    cloud.backend.publish(id, _org);
  }
  await ipad.sync();
  addTearDown(() => expect(cloud.emptied, isEmpty));
  return (cloud, phone, ipad);
}

/// Ben's public song in Ana's personal setlist, synced on her iPad.
Future<(Cloud, Device, Device)> _withBensSong() async {
  final cloud = Cloud();
  final bens = await Device.start(cloud, 'bens', user: _ben);
  await bens.addSong(_s3);
  await bens.sync();
  cloud.backend.publish(_s3, _org);
  cloud.show(_s3, public: true);
  final ipad = await Device.start(cloud, 'ipad');
  await ipad.sync();
  await ipad.addSong(_s1);
  addTearDown(() => expect(cloud.emptied, isEmpty));
  return (cloud, bens, ipad);
}

void main() {
  // Every device of a test has its own database.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('another account\'s row hides the song (O1)', () {
    test('Ben renames a band setlist on the shared iPad', () async {
      final (cloud, _, ipad) = await _band();
      await ipad.make([_s1], band: true);
      await ipad.sync();
      await ipad.editSong(_s1, 'D'); // Unsent: her row stays hers.
      await ipad.switchTo(_ben);
      // Ben's copy of the setlist comes from a download.
      cloud.backend.touch(cloud.backend.rows('setlists').single, const {});
      await ipad.sync();
      expect(await ipad.songsOf(), [_s1]);

      await ipad.rename('Renamed');
      await ipad.sync();

      expect(cloud.backend.rows('setlists').single['title'], 'Renamed');
      expect(cloud.link(_entry(1)), _s1);
    });

    test('Ben renames his personal setlist with her public song', () async {
      final cloud = Cloud();
      final ipad = await Device.start(cloud, 'ipad');
      await ipad.addSong(_s1);
      await ipad.sync();
      cloud.backend.publish(_s1, _org);
      cloud.show(_s1, public: true);
      final bens = await Device.start(cloud, 'bens', user: _ben);
      await bens.sync();
      await bens.make([_s1]);
      await bens.sync();
      await ipad.editSong(_s1, 'D');
      await ipad.switchTo(_ben);
      await ipad.sync();
      expect(await ipad.songsOf(), [_s1]);

      await ipad.rename('Renamed');
      await ipad.sync();

      expect(cloud.link(_entry(1)), _s1);
      expect(cloud.emptied, isEmpty);
    });
  });

  group('two devices syncing at once', () {
    for (final band in [false, true]) {
      final kind = band ? 'band' : 'personal';
      test('a $kind setlist downloaded before its song keeps the link', () async {
        final cloud = Cloud();
        final phone = await Device.start(cloud, 'phone');
        final other = await Device.start(
          cloud,
          'other',
          user: band ? _ben : _ana,
        );
        await phone.addSong(_s1);
        if (band) {
          await phone.sync();
          cloud.backend.publish(_s1, _org);
        }
        var sent = false;
        cloud.during = (request) async {
          // After the other device listed the songs, before it lists setlists.
          if (sent ||
              request.table != 'setlists' ||
              request.url.queryParameters['select'] != 'id,updated_at') {
            return;
          }
          sent = true;
          if (!band) await phone.sync();
          await phone.make([_s1], band: band);
          await phone.sync();
        };
        if (band) {
          // Published after the other device listed the repertoire.
          cloud.backend.unpublish(_s1);
          final before = cloud.during!;
          cloud.during = (request) async {
            if (request.table == 'setlists' && !sent) {
              cloud.backend.publish(_s1, _org);
            }
            await before(request);
          };
        }

        await other.sync();
        expect(sent, isTrue);
        expect(await other.has(_s1), isFalse, reason: 'the song is not here');
        expect(await other.songsOf(), [_s1]);
        await other.rename('Renamed');
        await other.sync();

        expect(cloud.link(_entry(1)), _s1);
        expect(await other.has(_s1), isTrue, reason: 'it came with this sync');
        expect(cloud.emptied, isEmpty);
      });
    }
  });

  group('the song left before the first send', () {
    test('a band entry goes up with its title, without a link', () async {
      final (cloud, _, ipad) = await _band();
      await ipad.make([_s1], band: true);
      cloud.backend.unpublish(_s1);

      await ipad.sync();

      expect(cloud.link(_entry(1)), isNull);
      expect(cloud.item(_entry(1))!['title_snapshot'], 'Song $_s1');
    });

    test('also when the row is another account\'s by then', () async {
      final (cloud, _, ipad) = await _band();
      await ipad.switchTo(_ben);
      await ipad.sync();
      await ipad.make([_s1], band: true);
      // Ana signs in and takes the row, edits it, and the song leaves.
      await ipad.switchTo(_ana);
      await (ipad.db.update(ipad.db.songs)..where((t) => t.id.equals(_s1)))
          .write(const SongsCompanion(accountId: Value(_ana)));
      cloud.backend.unpublish(_s1);
      await ipad.switchTo(_ben);

      await ipad.sync();

      expect(cloud.link(_entry(1)), isNull);
      expect(cloud.item(_entry(1))!['title_snapshot'], 'Song $_s1');
    });
  });

  group('a row removed by another account\'s sync (O2)', () {
    for (final band in [false, true]) {
      final kind = band ? 'band' : 'personal';
      test('a $kind entry never sent keeps its title'
          '${band ? '' : ' and its link'}', () async {
        final (cloud, _, ipad) = await _band();
        await ipad.make([_s1], band: band);
        await ipad.switchTo(_ben);
        await ipad.sync();
        cloud.backend.unpublish(_s1);
        await ipad.sync();
        expect(await ipad.db.select(ipad.db.songs).get(), isEmpty);
        await ipad.switchTo(_ana);

        await ipad.sync();

        expect(cloud.link(_entry(1)), band ? isNull : _s1);
        expect(cloud.item(_entry(1))!['title_snapshot'], 'Song $_s1');
      });
    }
  });

  group('the read after creating the song fails (O3)', () {
    test('the setlist of the same sync links it all the same', () async {
      final cloud = Cloud();
      final ipad = await Device.start(cloud, 'ipad');
      await ipad.addSong(_s1);
      await ipad.make([_s1]);
      cloud.backend.error = (r) =>
          r.method == 'GET' &&
              r.table == 'song_versions' &&
              r.url.queryParameters['select'] == 'updated_at,song_id'
          ? const BackendError(500, 'XX000', 'boom')
          : null;

      expect((await ipad.trySync()).isSuccess, isFalse);

      expect(cloud.link(_entry(1)), _s1);
      expect(cloud.emptied, isEmpty);
    });

    test('after answers lost over several syncs the device keeps the link and '
        'sends it', () async {
      final cloud = Cloud();
      final ipad = await Device.start(cloud, 'ipad');
      await ipad.addSong(_s1);
      await ipad.make([_s1]);
      cloud.backend.loseAnswer = (r) =>
          r.method == 'POST' && r.table == 'song_versions';
      await ipad.trySync();
      cloud.backend.loseAnswer = null;
      // An error answer: the client retries a dropped read with long waits.
      cloud.backend.error = (r) => r.table == 'song_versions'
          ? const BackendError(500, 'XX000', 'boom')
          : null;
      await ipad.trySync();
      await ipad.trySync();
      expect(await ipad.songsOf(), [_s1]);
      cloud.backend.error = null;

      await ipad.sync();

      expect(cloud.link(_entry(1)), _s1);
      expect(await ipad.songsOf(), [_s1]);
      expect(cloud.emptied, isEmpty);
    });
  });

  group('a deletion on the shared device that was refused', () {
    for (final band in [false, true]) {
      final kind = band ? 'band' : 'personal';
      test('keeps the link of a $kind entry until it goes through', () async {
        final (cloud, _, ipad) = await _band();
        await ipad.make([_s1], band: band);
        await ipad.sync();
        await ipad.deleteSong(_s1);
        cloud.backend.error = (r) =>
            r.method == 'DELETE' && r.table == 'song_versions'
            ? const BackendError(403, '42501', 'refused')
            : null;
        await ipad.rename('Renamed');

        await ipad.trySync();

        expect(cloud.backend.rows('setlists').single['title'], 'Renamed');
        expect(cloud.link(_entry(1)), _s1);

        cloud.backend.error = null;
        await ipad.sync();
        expect(cloud.backend.version(_s1), isNull);
        expect(cloud.link(_entry(1)), isNull, reason: 'the server unlinks it');
      });
    }

    test('Ben\'s sync links a song Ana deleted and never sent', () async {
      final (cloud, _, ipad) = await _band();
      await ipad.deleteSong(_s1);
      await ipad.switchTo(_ben);
      await ipad.make([_s1], band: true);

      await ipad.sync();

      expect(cloud.link(_entry(1)), _s1);
    });
  });

  group('a song deleted before its entry was sent (O5)', () {
    for (final band in [false, true]) {
      final kind = band ? 'band' : 'personal';
      test('a $kind entry keeps the title', () async {
        final (cloud, _, ipad) = await _band();
        await ipad.make([_s1], band: band);
        await ipad.deleteSong(_s1);

        await ipad.sync();

        expect(cloud.link(_entry(1)), isNull);
        expect(cloud.item(_entry(1))!['title_snapshot'], 'Song $_s1');
        expect(cloud.item(_entry(1))!['artist_snapshot'], 'A');
      });
    }
  });

  group('a song deleted or taken from the band', () {
    for (final (kind, band, delete) in [
      ('personal entry of a deleted song', false, true),
      ('band entry of a deleted song', true, true),
      ('band entry of a song taken from the band', true, false),
    ]) {
      test(
        'a $kind keeps its title, and the next sync of an edit works',
        () async {
          final (cloud, phone, ipad) = await _band();
          await ipad.make([_s1], band: band);
          await ipad.sync();
          if (delete) {
            await phone.deleteSong(_s1);
            await phone.sync();
          } else {
            cloud.backend.unpublish(_s1);
          }
          // The iPad has not heard of it: the link is not sent, and the sync
          // does not fail.
          await ipad.rename('Renamed');

          await ipad.sync();

          expect(cloud.link(_entry(1)), isNull);
          expect(cloud.item(_entry(1))!['title_snapshot'], 'Song $_s1');
          expect(cloud.backend.rows('setlists').single['title'], 'Renamed');
        },
      );
    }
  });

  group('the words of an entry whose song is gone', () {
    for (final band in [false, true]) {
      final kind = band ? 'band' : 'personal';

      /// A synced $kind entry of the first song, its title then [change]d, and
      /// the song deleted.
      Future<(Cloud, Device)> gone(
        Future<void> Function(Cloud cloud, Device ipad) change,
      ) async {
        final (cloud, _, ipad) = await _band();
        await ipad.make([_s1], band: band);
        await ipad.sync();
        await change(cloud, ipad);
        await ipad.deleteSong(_s1);
        await ipad.sync();
        expect(cloud.link(_entry(1)), isNull);
        await ipad.rename('Renamed');
        await ipad.sync();
        return (cloud, ipad);
      }

      test('a $kind entry keeps the newer title the cloud has', () async {
        final (cloud, _) = await gone((cloud, ipad) async {
          await ipad.renameSong(_s1, 'NEW');
          await ipad.rename('Edited');
          await ipad.sync();
          expect(cloud.item(_entry(1))!['title_snapshot'], 'NEW');
        });

        expect(cloud.item(_entry(1))!['title_snapshot'], 'NEW');
      });

      test(
        'a $kind entry the cloud left untitled gets the device\'s title',
        () async {
          final (cloud, _) = await gone((cloud, ipad) async {
            cloud.item(_entry(1))!['title_snapshot'] = 'Untitled';
          });

          expect(cloud.item(_entry(1))!['title_snapshot'], 'Song $_s1');
        },
      );
    }
  });

  group('entries with and without a link in one setlist', () {
    for (final band in [false, true]) {
      final kind = band ? 'band' : 'personal';
      test('a $kind setlist leaves every one right', () async {
        final (cloud, _, ipad) = await _band([_s1, _s2]);
        await ipad.make([_s1, _s2], band: band);
        await ipad.sync();
        // The device no longer knows the second song; a new entry has none
        // the cloud can hold.
        await ipad.forgetSong(_entry(2), dirty: true);
        // The forgotten one moves too: its link is one the account sees, not a
        // hidden one.
        await ipad.setItems(
          (items) => [
            items[1],
            items[0],
            SetlistItem(id: _entry(3), songId: _sample, orderIndex: 2),
          ],
        );

        await ipad.sync();

        expect(cloud.links, {_entry(1): _s1, _entry(2): _s2, _entry(3): null});
        expect(cloud.item(_entry(2))!['position'], 0);
      });
    }

    test('only UUIDs are asked about', () async {
      for (final band in [false, true]) {
        final (cloud, _, ipad) = await _band();
        await ipad.make([_sample, _s1], band: band);
        await ipad.sync();
        final asked = [
          for (final line in cloud.backend.log)
            for (final part in Uri.splitQueryString(
              line.substring(line.indexOf('?') + 1),
            ).entries)
              if (const {'id', 'version_id'}.contains(part.key) &&
                  part.value.startsWith('in.(') &&
                  (line.startsWith('GET song_versions') ||
                      line.startsWith('GET organization_repertoire')))
                ...part.value.substring(4, part.value.length - 1).split(','),
        ];
        expect(asked, isNotEmpty);
        expect(
          asked.where((id) => !SyncPolicy.isUuid(id.replaceAll('"', ''))),
          isEmpty,
        );
        expect(cloud.link(_entry(2)), _s1);
        expect(await ipad.songsOf(), [_sample, _s1], reason: 'samples stay');
      }
    });
  });

  group('a personal entry whose song is now hidden', () {
    /// Ana's personal setlist: her song, then Ben's, which he hides.
    Future<(Cloud, Device)> hidden() async {
      final (cloud, _, ipad) = await _withBensSong();
      await ipad.make([_s1, _s3]);
      await ipad.sync();
      cloud.backend.unpublish(_s3);
      cloud.show(_s3, public: false);
      return (cloud, ipad);
    }

    test('keeps its link when only the setlist is renamed', () async {
      final (cloud, ipad) = await hidden();
      await ipad.rename('Renamed');

      await ipad.sync();

      expect(cloud.backend.rows('setlists').single['title'], 'Renamed');
      expect(cloud.links, {_entry(1): _s1, _entry(2): _s3});
    });

    for (final (name, change) in [
      ('its key changes', (SetlistItem i) => i.copyWith(keyOverride: 'D')),
      ('its tempo changes', (SetlistItem i) => i.copyWith(tempoOverride: 90)),
      ('its notes change', (SetlistItem i) => i.copyWith(notes: 'slow')),
    ]) {
      test('loses it when $name, and the setlist still syncs', () async {
        final (cloud, ipad) = await hidden();
        await ipad.setItems((items) => [items[0], change(items[1])]);

        await ipad.sync();

        expect(cloud.links, {_entry(1): _s1, _entry(2): null});
        expect(cloud.item(_entry(2))!['title_snapshot'], 'Song $_s3');
      });
    }

    test('loses it when it is moved', () async {
      final (cloud, ipad) = await hidden();
      await ipad.setItems((items) => [items[1], items[0]]);

      await ipad.sync();

      expect(cloud.links, {_entry(1): _s1, _entry(2): null});
      expect(cloud.item(_entry(2))!['position'], 0);
    });

    test('loses it when another entry above it is removed', () async {
      final (cloud, ipad) = await hidden();
      await ipad.setItems((items) => [items[1]]);

      await ipad.sync();

      expect(cloud.links, {_entry(2): null});
      expect(cloud.item(_entry(2))!['position'], 0);
    });
  });

  group('the device forgot a link the cloud has', () {
    for (final band in [false, true]) {
      final kind = band ? 'band' : 'personal';
      test('a $kind entry gets its song back on the next sync', () async {
        final (cloud, _, ipad) = await _band();
        await ipad.make([_s1], band: band);
        await ipad.sync();
        await ipad.forgetSong(_entry(1));
        cloud.backend.writes.clear();

        await ipad.sync();

        expect(await ipad.songsOf(), [_s1]);
        expect(cloud.backend.writes, isEmpty);
        expect((await ipad.sync()).pulledCount, 0);
      });
    }

    test('somebody else\'s song comes back to the device with it', () async {
      final (cloud, _, ipad) = await _withBensSong();
      await ipad.make([_s3]);
      await ipad.sync();
      await ipad.forgetSong(_entry(1));

      await ipad.sync();

      expect(await ipad.songsOf(), [_s3]);
      expect(await ipad.has(_s3), isTrue);
    });
  });

  group('the cloud forgot a link the device has', () {
    for (final band in [false, true]) {
      final kind = band ? 'band' : 'personal';
      test('a $kind entry keeps showing the song, and its next edit restores '
          'it when the repair could not', () async {
        final (cloud, _, ipad) = await _band();
        await ipad.make([_s1], band: band);
        await ipad.sync();
        cloud.oldAppEmpties(_entry(1));
        cloud.backend.writes.clear();
        cloud.backend.error = (r) =>
            r.method == 'PATCH' && r.table == 'setlist_items'
            ? const BackendError(500, 'XX000', 'boom')
            : null;

        await ipad.trySync();

        expect(await ipad.songsOf(), [_s1]);
        expect(cloud.backend.writes, isEmpty);
        // The repair still fails: only the edit can send the link.
        await ipad.rename('Renamed');
        await ipad.trySync();
        expect(cloud.link(_entry(1)), _s1);
      });
    }

    test(
      'also for somebody else\'s public song in a personal setlist',
      () async {
        final (cloud, _, ipad) = await _withBensSong();
        cloud.backend.unpublish(_s3); // Public is all that shows it.
        await ipad.make([_s3]);
        await ipad.sync();
        cloud.oldAppEmpties(_entry(1));

        await ipad.sync();

        expect(await ipad.songsOf(), [_s3]);
        expect(await ipad.has(_s3), isTrue);
        await ipad.rename('Renamed');
        await ipad.sync();
        expect(cloud.link(_entry(1)), _s3);
      },
    );

    test('a song already added again is not put in twice', () async {
      final (cloud, phone, ipad) = await _band();
      await ipad.make([_s1], band: true);
      await ipad.sync();
      await phone.sync();
      cloud.oldAppEmpties(_entry(1));
      // A device that never had the link adds the song again.
      await phone.forgetSong(_entry(1));
      await (phone.db.update(phone.db.setlists))
          .write(const SetlistsCompanion(remoteUpdatedAt: Value('stale')));
      await phone.sync();
      await phone.forgetSong(_entry(1));
      await phone.setItems(
        (items) => [
          ...items,
          SetlistItem(id: _entry(2), songId: _s1, orderIndex: 1),
        ],
      );
      await phone.sync();

      await ipad.sync();

      expect(await ipad.songsOf(), ['', _s1]);
      await ipad.rename('Renamed');
      await ipad.sync();
      expect(cloud.links, {_entry(1): null, _entry(2): _s1});
    });

    test('a song that left the band is not given back', () async {
      final (cloud, _, ipad) = await _band();
      await ipad.make([_s1], band: true);
      await ipad.sync();
      cloud.backend.unpublish(_s1);
      cloud.backend.touch(cloud.backend.rows('setlists').single, const {});

      await ipad.sync();

      expect(await ipad.songsOf(), ['']);
      expect((await ipad.setlist()).items.single.titleSnapshot, 'Song $_s1');
    });
  });

  group('the cloud is repaired', () {
    /// A synced $kind setlist of one entry per song on Ana's iPad, then
    /// emptied by the old app.
    Future<(Cloud, Device, Device)> emptied({
      bool band = true,
      List<String> songs = const [_s1],
    }) async {
      final (cloud, phone, ipad) = await _band(songs);
      await ipad.make(songs, band: band);
      await ipad.sync();
      for (var i = 0; i < songs.length; i++) {
        cloud.oldAppEmpties(_entry(i + 1));
      }
      cloud.backend.writes.clear();
      cloud.backend.log.clear();
      return (cloud, phone, ipad);
    }

    Map<String, dynamic> stored(Cloud cloud) =>
        cloud.backend.rows('setlists').single;

    /// The read right before a repair.
    bool beforeRepair(BackendRequest r) =>
        r.method == 'GET' &&
        r.table == 'setlists' &&
        r.url.queryParameters['select']!.startsWith('title,');

    bool fills(BackendRequest r) =>
        r.method == 'PATCH' && r.table == 'setlist_items';

    bool touches(BackendRequest r) =>
        r.method == 'PATCH' && r.table == 'setlists';

    const repair = ['PATCH setlist_items', 'PATCH setlists'];

    /// Nothing is written, and nothing is downloaded after the first sync.
    Future<void> quiet(Cloud cloud, Device device) async {
      cloud.backend.writes.clear();
      await device.sync();
      expect((await device.sync()).pulledCount, 0);
      expect(cloud.backend.writes, isEmpty);
    }

    for (final band in [false, true]) {
      final kind = band ? 'band' : 'personal';
      test('the ${band ? 'administrator' : 'owner'}\'s device restores a '
          '$kind link without an edit', () async {
        final (cloud, _, ipad) = await emptied(band: band);
        final editedAt = stored(cloud)['edited_at'];
        final stamp = stored(cloud)['updated_at'];

        await ipad.sync();

        expect(cloud.link(_entry(1)), _s1);
        expect(cloud.backend.writes, repair);
        expect(stored(cloud)['edited_at'], editedAt);
        expect(stored(cloud)['title'], 'Gig');
        expect(stored(cloud)['updated_at'], isNot(stamp));
        cloud.backend.writes.clear();
        expect((await ipad.sync()).pulledCount, 1, reason: 'the new stamp');
        expect((await ipad.sync()).pulledCount, 0);
        expect(cloud.backend.writes, isEmpty);
      });
    }

    test('a member who is no administrator changes nothing and sees no '
        'error', () async {
      final (cloud, phone, ipad) = await _band();
      await phone.make([_s1], band: true);
      await phone.sync();
      cloud.backend.plainMembers.add(_ben);
      await ipad.switchTo(_ben);
      await ipad.sync();
      cloud.oldAppEmpties(_entry(1));
      cloud.backend.writes.clear();
      cloud.backend.log.clear();
      final stamp = stored(cloud)['updated_at'];

      await ipad.sync();
      await ipad.sync();

      expect(
        cloud.backend.log.any((l) => l.startsWith('PATCH setlist_i')),
        isTrue,
      );
      expect(cloud.backend.writes, isEmpty);
      expect(
        cloud.backend.log.where((l) => l.startsWith('PATCH setlists')),
        isEmpty,
        reason: 'nothing was filled, so nothing is touched',
      );
      expect(cloud.link(_entry(1)), isNull);
      expect(stored(cloud)['updated_at'], stamp);
      expect(await ipad.songsOf(), [_s1]);
    });

    test('a sync with nothing to repair asks and writes nothing', () async {
      final (cloud, _, ipad) = await _band();
      await ipad.make([_s1, _sample], band: true);
      await ipad.sync();
      cloud.backend.writes.clear();
      cloud.backend.log.clear();

      await ipad.sync();

      expect(cloud.backend.writes, isEmpty);
      expect(
        cloud.backend.log.where((l) => l.contains('select=title')),
        isEmpty,
      );
    });

    test('a song already added again is not given to the old entry', () async {
      final (cloud, _, ipad) = await _band();
      await ipad.make([_s1], band: true);
      await ipad.sync();
      // Another device's send that has not stamped the setlist yet.
      cloud.items.add({
        ...cloud.item(_entry(1))!,
        'id': _entry(2),
        'position': 1,
      });
      cloud.item(_entry(1))!['version_id'] = null;
      cloud.backend.writes.clear();

      await ipad.sync();

      expect(cloud.links, {_entry(1): null, _entry(2): _s1});
      expect(cloud.backend.writes, isEmpty);
    });

    test('two empty entries do not both get the same song', () async {
      final (cloud, _, ipad) = await _band();
      await ipad.make([_s1, _s1], band: true);
      await ipad.sync();
      cloud.item(_entry(1))!['version_id'] = null;
      cloud.item(_entry(2))!['version_id'] = null;

      await ipad.sync();
      await ipad.sync();

      expect(cloud.links.values.where((v) => v == _s1), hasLength(1));
      expect(cloud.repairedTwice, isEmpty);
    });

    test('an entry removed elsewhere does not keep its song from '
        'another', () async {
      final (cloud, _, ipad) = await _band();
      await ipad.make([_s1, _s1], band: true);
      await ipad.sync();
      cloud.items.removeWhere((i) => i['id'] == _entry(1));
      cloud.item(_entry(2))!['version_id'] = null;

      await ipad.sync();

      expect(cloud.links, {_entry(2): _s1});
    });

    for (final band in [false, true]) {
      final kind = band ? 'band' : 'personal';
      test('a song that leaves between the listing and the repair of a $kind '
          'entry is no error, and the others are restored', () async {
        final (cloud, _, ipad) = await emptied(band: band, songs: [_s1, _s2]);
        cloud.during = (request) async {
          if (!fills(request) || cloud.backend.version(_s1) == null) return;
          if (band) {
            cloud.backend.unpublish(_s1);
          } else {
            cloud.backend
                .rows('song_versions')
                .removeWhere((v) => v['id'] == _s1);
          }
        };

        await ipad.sync();

        expect(cloud.links, {_entry(1): null, _entry(2): _s2});
        expect(cloud.backend.writes, repair);
        cloud.during = null;
        await quiet(cloud, ipad);
      });
    }

    test('a repair the row security refuses is no error', () async {
      final (cloud, _, ipad) = await emptied();
      cloud.backend.error = (r) =>
          fills(r) ? const BackendError(403, '42501', 'refused') : null;

      await ipad.sync();

      expect(
        cloud.backend.log.where((l) => l.startsWith('PATCH setlist_i')),
        hasLength(1),
      );
      expect(cloud.backend.writes, isEmpty);
      expect(cloud.link(_entry(1)), isNull);
    });

    test('any other failure of a repair is an error, and the others are '
        'restored', () async {
      final (cloud, _, ipad) = await emptied(songs: [_s1, _s2]);
      cloud.backend.error = (r) =>
          fills(r) && r.url.queryParameters['id'] == 'eq.${_entry(1)}'
          ? const BackendError(500, 'XX000', 'boom')
          : null;

      final result = await ipad.trySync();

      expect(result.errorMessage, startsWith('1 item(s)'));
      expect(cloud.links, {_entry(1): null, _entry(2): _s2});
    });

    test('an entry removed elsewhere meanwhile does not come back', () async {
      final (cloud, _, ipad) = await emptied();
      cloud.during = (request) async {
        if (fills(request)) cloud.items.clear();
      };

      await ipad.sync();

      expect(cloud.items, isEmpty);
      expect(cloud.backend.writes, isEmpty);
    });

    test('a setlist removed between the listing and the repair is left '
        'alone', () async {
      final (cloud, _, ipad) = await emptied();
      cloud.during = (request) async {
        if (!beforeRepair(request)) return;
        cloud.backend.rows('setlists').clear();
        cloud.items.clear();
      };

      await ipad.sync();

      expect(cloud.backend.rows('setlists'), isEmpty);
      expect(cloud.backend.writes, isEmpty);
    });

    test('an unsent rename on another device beats the repair', () async {
      final (cloud, phone, ipad) = await emptied();
      await ipad.sync();
      await phone.sync();
      cloud.oldAppEmpties(_entry(1));
      await phone.rename('From the phone');

      await ipad.sync();
      expect(cloud.link(_entry(1)), _s1);
      await phone.sync();

      expect(stored(cloud)['title'], 'From the phone');
      expect(cloud.link(_entry(1)), _s1);
      expect((await phone.setlist()).title, 'From the phone');
    });

    test('an unsent removal on another device beats the repair', () async {
      final (cloud, phone, ipad) = await emptied(songs: [_s1, _s2]);
      await ipad.sync();
      await phone.sync();
      cloud.oldAppEmpties(_entry(1));
      await phone.setItems((items) => [items[1]]);

      await ipad.sync();
      await phone.sync();
      await ipad.sync();

      expect(cloud.links, {_entry(2): _s2});
      expect(await ipad.songsOf(), [_s2]);
    });

    test('a setlist with an edit that could not be sent is not '
        'repaired', () async {
      final (cloud, _, ipad) = await emptied();
      await ipad.rename('Unsent');
      cloud.backend.error = (r) =>
          r.method == 'POST' && r.table == 'setlist_items'
          ? const BackendError(500, 'XX000', 'boom')
          : null;

      await ipad.trySync();

      expect(
        cloud.backend.log.where((l) => l.startsWith('PATCH setlist_i')),
        isEmpty,
      );
      expect(cloud.link(_entry(1)), isNull);
    });

    test('two devices repairing at once fill the link once', () async {
      final (cloud, phone, ipad) = await emptied();
      cloud.backend.touch(stored(cloud), const {});
      // The phone gets the setlist while the link is still there.
      cloud.item(_entry(1))!['version_id'] = _s1;
      await phone.sync();
      cloud.oldAppEmpties(_entry(1));
      cloud.backend.writes.clear();
      var other = false;
      cloud.during = (request) async {
        if (other || !fills(request)) return;
        other = true;
        await phone.sync();
      };

      await ipad.sync();

      expect(other, isTrue);
      expect(cloud.link(_entry(1)), _s1);
      expect(cloud.backend.writes, repair);
      cloud.during = null;
      await quiet(cloud, ipad);
      await quiet(cloud, phone);
    });

    for (final (name, lost) in [('the link', fills), ('the stamp', touches)]) {
      test(
        'a lost answer after writing $name leaves nothing to redo',
        () async {
          final (cloud, _, ipad) = await emptied();
          cloud.backend.loseAnswer = lost;

          expect((await ipad.trySync()).isSuccess, isFalse);

          expect(cloud.link(_entry(1)), _s1);
          cloud.backend.loseAnswer = null;
          await quiet(cloud, ipad);
          expect(await ipad.songsOf(), [_s1]);
        },
      );
    }

    for (final (name, moment) in [
      ('before the link', fills),
      ('before the stamp', touches),
    ]) {
      test('a setlist the old app writes $name gets a later stamp, with its '
          'title', () async {
        final (cloud, _, ipad) = await emptied();
        final editedAt = stored(cloud)['edited_at'];
        Object? theirs;
        cloud.during = (request) async {
          if (theirs != null || !moment(request)) return;
          cloud.backend.touch(stored(cloud), {'title': 'Old app'});
          theirs = stored(cloud)['updated_at'];
        };

        await ipad.sync();

        expect(cloud.link(_entry(1)), _s1);
        expect(stored(cloud)['title'], 'Old app');
        expect(stored(cloud)['updated_at'], isNot(theirs));
        expect(stored(cloud)['edited_at'], editedAt);
        cloud.during = null;
        await quiet(cloud, ipad);
        expect((await ipad.setlist()).title, 'Old app');
      });
    }

    test('a stamp that misses twice is left, without an error', () async {
      final (cloud, _, ipad) = await emptied();
      var writes = 0;
      cloud.during = (request) async {
        // Bounded, so that a repair that kept trying would end too.
        if (!touches(request) || writes == 5) return;
        cloud.backend.touch(stored(cloud), {'title': 'Old app ${++writes}'});
      };

      await ipad.sync();

      expect(
        cloud.backend.log.where((l) => l.startsWith('PATCH setlists')),
        hasLength(2),
      );
      expect(cloud.backend.writes, ['PATCH setlist_items']);
      expect(stored(cloud)['title'], 'Old app 2');
      cloud.during = null;
      await quiet(cloud, ipad);
    });

    test('a link the old app empties again is restored again', () async {
      final (cloud, _, ipad) = await emptied();
      await ipad.sync();
      cloud.oldAppEmpties(_entry(1));

      await ipad.sync();

      expect(cloud.link(_entry(1)), _s1);
      await quiet(cloud, ipad);
    });

    for (final (name, moment, written) in [
      ('before the link is written', beforeRepair, <String>[]),
      ('before the stamp is written', fills, ['PATCH setlist_items']),
    ]) {
      test('signing out $name stops the repair', () async {
        final (cloud, _, ipad) = await emptied();
        cloud.during = (request) async {
          if (moment(request)) await ipad.signOut();
        };

        expect((await ipad.trySync()).isSuccess, isFalse);

        expect(cloud.backend.writes, written);
      });
    }
  });

  // Accepted: the only way to stop it would be to send an empty link.
  test('an entry whose link another device sends late stays beside the song '
      'added again', () async {
    final (cloud, phone, ipad) = await _band();
    cloud.backend.unpublish(_s1);
    await phone.make([_s1], band: true);
    await phone.sync(); // Not in the repertoire: no link.
    cloud.backend.publish(_s1, _org);
    await ipad.sync();
    expect(await ipad.songsOf(), ['']);
    await phone.rename('From the phone');
    await ipad.setItems(
      (items) => [
        ...items,
        SetlistItem(id: _entry(2), songId: _s1, orderIndex: 1),
      ],
    );

    await phone.sync(); // Sends the link it kept.
    await ipad.sync(); // The newer save leaves that link alone.

    expect(cloud.links, {_entry(1): _s1, _entry(2): _s1});
    await ipad.sync();
    expect(await ipad.songsOf(), [_s1, _s1], reason: 'both stay');
  });

  group('a song only in another band\'s repertoire', () {
    const otherBand = '44444444-4444-4444-8444-444444444444';

    /// Ana runs both bands; her song is in this one's repertoire.
    Future<(Cloud, Device)> twoBands() async {
      final (cloud, _, ipad) = await _band();
      cloud.backend.orgs[_ana] = [_org, otherBand];
      return (cloud, ipad);
    }

    void moveToOtherBand(Cloud cloud) {
      cloud.backend.unpublish(_s1);
      cloud.backend.publish(_s1, otherBand);
    }

    test('is not sent as a link', () async {
      final (cloud, ipad) = await twoBands();
      await ipad.make([_s1], band: true);
      moveToOtherBand(cloud);

      await ipad.sync();

      expect(cloud.link(_entry(1)), isNull);
      expect(cloud.item(_entry(1))!['title_snapshot'], 'Song $_s1');
    });

    test('is not kept for an entry the cloud unlinked', () async {
      final (cloud, ipad) = await twoBands();
      await ipad.make([_s1], band: true);
      await ipad.sync();
      moveToOtherBand(cloud);
      cloud.backend.touch(cloud.backend.rows('setlists').single, const {});

      await ipad.sync();

      expect(await ipad.songsOf(), ['']);
    });
  });

  test('another account\'s copy of a song names no new entry', () async {
    final cloud = Cloud();
    final ipad = await Device.start(cloud, 'ipad');
    await ipad.addSong(_s1, title: 'Private title');
    await ipad.sync();
    await ipad.editSong(_s1, 'D');
    await ipad.switchTo(_ben);

    await ipad.make([_s1]);
    await ipad.sync();

    expect((await ipad.setlist()).items.single.titleSnapshot, isNull);
    expect(cloud.item(_entry(1))!['title_snapshot'], 'Untitled');
    expect(cloud.emptied, isEmpty);
  });

  test('random use on two devices never loses a link', () async {
    var repairs = 0;
    for (var seed = 0; seed < _seeds; seed++) {
      repairs += await _runSeed(seed);
    }
    expect(repairs, isPositive, reason: 'no run reached a repair');
  }, timeout: const Timeout(Duration(minutes: 5)));
}

// ---- Randomized -------------------------------------------------------------

const _personalList = 'cccccccc-0000-4000-8000-000000000011';
const _bandList = 'cccccccc-0000-4000-8000-000000000012';
const _lists = [_personalList, _bandList];

/// What the run did, to check the end against.
class Model {
  /// The song each entry was made with.
  final created = <String, String>{};

  /// The entries of each setlist after its latest edit.
  final latest = <String, Set<String>>{};

  /// Setlists that two devices sent at once: their writes can mix, which
  /// whole-setlist "newest edit wins" does not cover.
  final racy = <String>{};

  /// Entries removed on a device, for Undo.
  final removed = <Device, (String, SetlistItem)>{};

  final log = <String>[];
  var entries = 100;
}

class World {
  World(this.random, this.cloud, this.phone, this.ipad);

  final Random random;
  final Cloud cloud;
  final Device phone;
  final Device ipad;
  final model = Model();

  T pick<T>(List<T> from) => from[random.nextInt(from.length)];

  List<Device> get devices => [phone, ipad];

  /// The setlist as the signed-in account of [device] can edit it.
  Future<Setlist?> editable(Device device, String id) async =>
      (await device.setlists.getSetlistById(id)).fold((_) => null, (s) {
        return s;
      });

  Future<bool> canEdit(Device device, String id) async {
    final row = await (device.db.select(
      device.db.setlists,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row != null && row.deletedAt == null && row.accountId == device.user;
  }

  Future<bool> isDirty(Device device, String id) async =>
      (await (device.db.select(
        device.db.setlists,
      )..where((t) => t.id.equals(id))).getSingleOrNull())?.isDirty ??
      false;
}

Future<void> _edit(
  World w,
  Device device,
  String id,
  List<SetlistItem> Function(List<SetlistItem>) change, {
  String? title,
}) async {
  final old = await w.editable(device, id);
  if (old == null) return;
  final next = change([...old.items]);
  await device.save(old.copyWith(items: next, title: title));
  w.model.latest[id] = {for (final i in next) i.id};
}

Future<void> _add(World w, Device d, String id) async {
  final old = await w.editable(d, id);
  if (old == null) return;
  final song = w.pick([_s1, _s2, _s3]);
  if (!await d.has(song) || old.items.any((i) => i.songId == song)) return;
  final entry = _entry(++w.model.entries);
  w.model.created[entry] = song;
  w.model.log.add('${d.name} adds $entry=$song to $id');
  await _edit(
    w,
    d,
    id,
    (items) => [
      ...items,
      SetlistItem(id: entry, songId: song, orderIndex: items.length),
    ],
  );
}

Future<void> _remove(World w, Device d, String id) async {
  final old = await w.editable(d, id);
  if (old == null || old.items.isEmpty) return;
  final gone = w.pick(old.items);
  w.model.removed[d] = (id, gone);
  w.model.log.add('${d.name} removes ${gone.id}');
  await _edit(w, d, id, (items) => items..removeWhere((i) => i.id == gone.id));
}

Future<void> _undo(World w, Device d) async {
  final last = w.model.removed.remove(d);
  if (last == null) return;
  final (id, entry) = last;
  if (!await w.canEdit(d, id)) return;
  final old = await w.editable(d, id);
  if (old == null ||
      old.items.any(
        (i) =>
            i.id == entry.id ||
            (entry.songId.isNotEmpty && i.songId == entry.songId),
      )) {
    return;
  }
  w.model.log.add('${d.name} undoes ${entry.id}');
  await _edit(w, d, id, (items) => items..add(entry));
}

Future<void> _reorder(World w, Device d, String id) async {
  w.model.log.add('${d.name} reorders $id');
  await _edit(w, d, id, (items) => items..shuffle(w.random));
}

Future<void> _rename(World w, Device d, String id) async {
  w.model.log.add('${d.name} renames $id');
  await _edit(w, d, id, (items) => items, title: 'Gig ${w.random.nextInt(99)}');
}

Future<void> _editOrDeleteSong(World w, Device d) async {
  final song = w.pick([_s1, _s2, _s3]);
  if (!await d.has(song)) return;
  if (w.random.nextInt(5) == 0) {
    w.model.log.add('${d.name} deletes $song');
    await d.deleteSong(song);
  } else {
    w.model.log.add('${d.name} edits $song');
    await d.editSong(song, w.pick(['C', 'D', 'E']));
  }
}

void _publishOrUnpublish(World w) {
  final song = w.pick([_s1, _s2, _s3]);
  if (w.cloud.backend.version(song) == null) return;
  final published = w.cloud.backend
      .rows('organization_repertoire')
      .any((r) => r['version_id'] == song);
  w.model.log.add('${published ? 'unpublish' : 'publish'} $song');
  if (published) {
    w.cloud.backend.unpublish(song);
  } else {
    w.cloud.backend.publish(song, _org);
  }
  if (song == _s3) w.cloud.show(_s3, public: !published);
}

/// A sync that may be cut short, may lose an answer, and may have the other
/// device sync in the middle of it. Only writes lose the connection: the client
/// retries a dropped read with waits of seconds, so reads get an error answer.
Future<void> _sync(World w, Device d) async {
  final other = d == w.phone ? w.ipad : w.phone;
  final kind = w.random.nextInt(7);
  final at = 1 + w.random.nextInt(kind < 2 ? 6 : 25);
  w.model.log.add(
    '${d.name}(${d.user == _ana ? 'ana' : 'ben'}) syncs $kind/$at',
  );
  var count = 0;
  var inner = false;
  bool here(BackendRequest r) => !inner && ++count == at;
  bool hereWrite(BackendRequest r) => r.isWrite && here(r);
  switch (kind) {
    case 0:
      w.cloud.backend.fail = hereWrite;
    case 1:
      w.cloud.backend.loseAnswer = hereWrite;
    case 2:
      w.cloud.backend.error = (r) =>
          here(r) ? const BackendError(500, 'XX000', 'boom') : null;
    case 3:
      w.cloud.during = (request) async {
        if (!here(request)) return;
        inner = true;
        for (final id in _lists) {
          if (await w.isDirty(d, id) && await w.isDirty(other, id)) {
            w.model.racy.add(id);
          }
        }
        w.model.log.add('  ${other.name} syncs meanwhile');
        await other.trySync();
        inner = false;
      };
  }
  await d.trySync();
  w.cloud.backend.fail = null;
  w.cloud.backend.loseAnswer = null;
  w.cloud.backend.error = null;
  w.cloud.during = null;
}

/// A device forgets the song of an entry, as the previous app version did, and
/// half the time edits the setlist before it syncs.
Future<void> _forget(World w, Device d, String id) async {
  final row = await (d.db.select(
    d.db.setlists,
  )..where((t) => t.id.equals(id))).getSingleOrNull();
  if (row == null) return;
  final known = [
    for (final i in setlistFromRow(row).items)
      if (SyncPolicy.isUuid(i.songId)) i.id,
  ];
  if (known.isEmpty) return;
  final entry = w.pick(known);
  w.model.log.add('${d.name} forgets the song of $entry');
  w.cloud.unlinked.add(entry);
  await d.forgetSong(entry, id: id, dirty: row.isDirty);
  if (w.random.nextBool() && await w.canEdit(d, id)) {
    await (w.random.nextBool() ? _reorder(w, d, id) : _rename(w, d, id));
  }
}

void _oldApp(World w) {
  final linked = [
    for (final item in w.cloud.items)
      if (item['version_id'] != null) item['id'] as String,
  ];
  if (linked.isEmpty) return;
  final entry = w.pick(linked);
  w.model.log.add('old app empties $entry');
  w.cloud.oldAppEmpties(entry);
}

Future<void> _act(World w) async {
  final d = w.pick(w.devices);
  final id = w.pick(_lists);
  switch (w.random.nextInt(18)) {
    case 0 || 1 || 2:
      await _add(w, d, id);
    case 3:
      await _remove(w, d, id);
    case 4:
      await _undo(w, d);
    case 5:
      await _reorder(w, d, id);
    case 6:
      await _rename(w, d, id);
    case 7:
      await _editOrDeleteSong(w, d);
    case 8:
      _publishOrUnpublish(w);
    case 9:
      w.model.log.add('the iPad switches account');
      await w.ipad.switchTo(w.ipad.user == _ana ? _ben : _ana);
    case 10:
      _oldApp(w);
    case 11 || 12:
      await _forget(w, d, id);
    default:
      await _sync(w, d);
  }
}

Future<void> _settle(World w) async {
  for (var round = 0; round < 3; round++) {
    await w.phone.sync();
    await w.ipad.switchTo(_ben);
    await w.ipad.sync();
    await w.ipad.switchTo(_ana);
    await w.ipad.sync();
  }
}

/// Once every link the devices know is back, one more round of syncs finds
/// nothing to do: no write, and after one download at most, no download.
Future<void> _quiet(World w, String seed) async {
  w.cloud.backend.writes.clear();
  for (final device in w.devices) {
    await device.sync();
    expect(
      (await device.sync()).pulledCount,
      0,
      reason: '$seed: ${device.name} keeps downloading',
    );
  }
  expect(w.cloud.backend.writes, isEmpty, reason: '$seed: still writing');
}

/// Every entry whose link the cloud can hold has it, when a device that may
/// write it still knows it, unless another entry has the song.
Future<void> _checkRepaired(World w, String seed) async {
  final backend = w.cloud.backend;
  for (final device in w.devices) {
    for (final id in _lists) {
      final row = await (device.db.select(
        device.db.setlists,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (row == null) continue;
      for (final i in setlistFromRow(row).items) {
        final stored = w.cloud.item(i.id);
        if (i.songId.isEmpty ||
            stored == null ||
            stored['version_id'] != null) {
          continue;
        }
        // Ana owns the personal setlist, and runs the band.
        final holdable = id == _bandList
            ? backend
                  .rows('organization_repertoire')
                  .any((r) => r['version_id'] == i.songId)
            : w.cloud._sees(_ana, i.songId);
        final taken = w.cloud.items.any(
          (o) => o['setlist_id'] == id && o['version_id'] == i.songId,
        );
        expect(
          !holdable || taken,
          isTrue,
          reason: '$seed: ${device.name} never restored ${i.id}',
        );
      }
    }
  }
}

Future<void> _check(World w, String seed) async {
  expect(w.cloud.emptied, isEmpty, reason: '$seed: a link was emptied');
  expect(
    w.cloud.repairedTwice,
    isEmpty,
    reason: '$seed: a repair put a song twice',
  );
  for (final item in w.cloud.items) {
    final id = item['id'] as String;
    expect(
      item['version_id'],
      anyOf(isNull, w.model.created[id]),
      reason: '$seed: $id has another song',
    );
    expect(
      item['title_snapshot'],
      isNot('Untitled'),
      reason: '$seed: $id is untitled',
    );
  }
  for (final id in _lists) {
    final inCloud = [
      for (final i in w.cloud.items)
        if (i['setlist_id'] == id) i,
    ];
    // One song in two linked entries only where one of the two was without a
    // link for a while, so that somebody could add the song again.
    final alwaysLinked = [
      for (final i in inCloud)
        if (!w.cloud.unlinked.contains(i['id'])) i['version_id'],
    ];
    expect(
      alwaysLinked.toSet().length,
      alwaysLinked.length,
      reason: '$seed: twice in $id',
    );
    if (!w.model.racy.contains(id)) {
      expect(
        {for (final i in inCloud) i['id']},
        w.model.latest[id],
        reason: '$seed: the entries of $id are not those of its latest edit',
      );
    }
    for (final device in w.devices) {
      final row = await (device.db.select(
        device.db.setlists,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (row == null) continue;
      final items = setlistFromRow(row).items;
      expect(
        {for (final i in items) i.id},
        {for (final i in inCloud) i['id']},
        reason: '$seed: ${device.name} differs from the cloud in $id',
      );
      // What a device keeps that the cloud has no link for repeats a song only
      // if the cloud once had both entries linked to it.
      for (final kept in items) {
        if (kept.songId.isEmpty || w.cloud.link(kept.id) != null) continue;
        expect(
          [
            for (final i in items)
              if (i.id != kept.id &&
                  i.songId == kept.songId &&
                  !w.cloud.doubled.contains((kept.id, i.id)))
                i.id,
          ],
          isEmpty,
          reason: '$seed: ${device.name} put ${kept.songId} twice in $id',
        );
      }
      for (final i in items) {
        expect(
          i.songId,
          anyOf('', w.model.created[i.id]),
          reason: '$seed: ${device.name} has another song in ${i.id}',
        );
        final link = w.cloud.link(i.id);
        if (link != null) {
          expect(
            i.songId,
            link,
            reason: '$seed: ${device.name} does not show ${i.id}',
          );
        }
      }
    }
  }
}

/// Returns how many links the run's repairs filled.
Future<int> _runSeed(int seed) async {
  _clock = 0;
  final cloud = Cloud();
  final phone = await Device.start(cloud, 'phone');
  final ipad = await Device.start(cloud, 'ipad', user: _ben);
  final w = World(Random(seed), cloud, phone, ipad);
  final name = 'seed $seed';
  try {
    await ipad.addSong(_s3);
    await ipad.sync();
    cloud.backend.publish(_s3, _org);
    cloud.show(_s3, public: true);
    await ipad.switchTo(_ana);
    await phone.addSong(_s1);
    await phone.addSong(_s2);
    await phone.sync();
    cloud.backend.publish(_s1, _org);
    cloud.backend.publish(_s2, _org);
    await ipad.sync();
    await phone.sync();
    // Both setlists start full.
    for (final (id, band, first, songs) in [
      (_personalList, false, 1, [_s1, _s3, _s2]),
      (_bandList, true, 11, [_s2, _s1, _s3]),
    ]) {
      await phone.make(songs, band: band, id: id, first: first);
      for (var i = 0; i < songs.length; i++) {
        w.model.created[_entry(first + i)] = songs[i];
      }
      w.model.latest[id] = {
        for (var i = 0; i < songs.length; i++) _entry(first + i),
      };
    }
    await phone.sync();
    await ipad.sync();
    for (var step = 0; step < _steps; step++) {
      await _act(w);
    }
    await _settle(w);
    await _quiet(w, name);
    await _checkRepaired(w, name);
    await _check(w, name);
  } catch (e) {
    // ignore: avoid_print
    print('$name failed:\n${w.model.log.join('\n')}');
    fail('$name: $e');
  } finally {
    await phone.db.close();
    await ipad.db.close();
  }
  return cloud.repairs;
}
