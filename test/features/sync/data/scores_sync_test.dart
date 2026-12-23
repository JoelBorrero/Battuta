/// No sync may lose notes, whatever the timing: real repositories and the real
/// sync service on an in-memory backend, one database per device.
library;

import 'dart:convert';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/services/supabase_client_manager.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_setlist_repository.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/score/data/repositories/drift_score_repository.dart';
import 'package:battuta/features/score/domain/entities/note_event.dart';
import 'package:battuta/features/score/domain/entities/rhythmic_value.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/score/domain/repositories/score_repository.dart';
import 'package:battuta/features/sharing/data/song_sharing_remote_data_source.dart';
import 'package:battuta/features/sharing/data/song_sharing_repository_impl.dart';
import 'package:battuta/features/sync/data/supabase_cloud_sync_service.dart';
import 'package:battuta/features/sync/domain/models/cloud_sync_result.dart';
import 'package:battuta/features/sync/presentation/providers/cloud_sync_provider.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../support/fake_account_session.dart';
import '../../../support/fake_song_backend.dart';
import '../../../support/fake_sync_backend.dart' show signedInClient;

const _me = '11111111-1111-4111-8111-111111111111';
const _ben = '22222222-2222-4222-8222-222222222222';
const _org = '33333333-3333-4333-8333-333333333333';
const _song = 'aaaaaaaa-0000-4000-8000-000000000001';
const _song2 = 'aaaaaaaa-0000-4000-8000-000000000002';

/// A time of the day the tests run "in": every edit and deletion gets one, so
/// which came first never depends on how fast the machine is.
DateTime at(int hour, [int minute = 0, int second = 0]) =>
    DateTime(2026, 6, 1, hour, minute, second);

/// One installation of the app. The time of its edits and deletions is written
/// into the rows after the repositories made them.
class Device {
  Device._(this.backend, this.name);

  static Future<Device> start(
    FakeSongBackend backend,
    String name, {
    String user = _me,
  }) async {
    final device = Device._(backend, name);
    device.db = AppDatabase(NativeDatabase.memory());
    device.session = FakeAccountSession();
    device.songs = DriftSongRepository(device.db, session: device.session);
    device.notes = DriftScoreRepository(device.db, session: device.session);
    device.service = SupabaseCloudSyncService(
      db: device.db,
      clientManager: SupabaseClientManager(),
      clientProvider: () => device.client,
    );
    addTearDown(device.db.close);
    await device.signIn(user);
    return device;
  }

  final FakeSongBackend backend;
  final String name;
  late final AppDatabase db;
  late final FakeAccountSession session;
  late final DriftSongRepository songs;
  late final DriftScoreRepository notes;
  late final SupabaseCloudSyncService service;
  SupabaseClient? client;

  Future<void> signIn(String user) async {
    final signedIn = await signedInClient(user, backend);
    addTearDown(signedIn.dispose);
    client = signedIn;
    session.signInAs(user);
  }

  /// What the app does on sign-out.
  Future<void> signOut() async {
    client = null;
    session.signInAs(null);
    await OrganizationsLocalCache(db).clearAllExcept(null);
  }

  Future<CloudSyncResult> trySync() => service.syncAll();

  Future<CloudSyncResult> sync() async {
    final result = await trySync();
    expect(result.isSuccess, isTrue, reason: '$name: ${result.errorMessage}');
    return result;
  }

  // ---- Songs ---------------------------------------------------------------

  Future<Song> song([String id = _song]) async =>
      (await songs.getSongById(id)).getOrElse((f) => fail('$name: $f'));

  Future<bool> has([String id = _song]) async =>
      (await songs.getSongById(id)).isRight();

  Future<String> lyric([String id = _song]) async =>
      (await song(id)).sections.first.lyrics ?? '';

  Future<void> addSong([String id = _song, DateTime? when]) async {
    final time = when ?? at(8);
    final saved = await songs.saveSong(
      Song(
        id: id,
        title: 'Song $id',
        artist: 'A',
        key: 'C',
        tempo: 100,
        sections: const [
          SongSection(
            id: 'verse',
            name: 'Verse',
            orderIndex: 0,
            lyrics: 'first words',
            chords: [
              ChordCell(root: 'C'),
              ChordCell(root: 'G'),
            ],
          ),
        ],
        createdAt: time,
        updatedAt: time,
      ),
    );
    expect(saved.isRight(), isTrue);
    await _stamp(id, time);
  }

  Future<void> _stamp(String id, DateTime time) =>
      (db.update(db.songs)..where((t) => t.id.equals(id))).write(
        SongsCompanion(
          editedAtMs: Value(time.millisecondsSinceEpoch),
          updatedAt: Value(time),
        ),
      );

  Future<void> _save(Song next, DateTime time) async {
    final saved = await songs.saveSong(next.copyWith(updatedAt: time));
    final id = saved.getOrElse((f) => fail('$name: $f')).id;
    await _stamp(id, time);
  }

  Future<void> editLyric(
    String text,
    DateTime time, [
    String id = _song,
  ]) async {
    final old = await song(id);
    await _save(
      old.copyWith(sections: [old.sections.first.copyWith(lyrics: text)]),
      time,
    );
  }

  Future<void> editKey(String key, DateTime time, [String id = _song]) async =>
      _save((await song(id)).copyWith(key: key), time);

  Future<void> delete(DateTime time, [String id = _song]) async {
    final deleted = await songs.deleteSong(id);
    expect(deleted.isRight(), isTrue);
    await (db.update(db.songs)
          ..where((t) => t.id.equals(id) & t.deletedAt.isNotNull()))
        .write(SongsCompanion(deletedAt: Value(time)));
  }

  /// What `deleteSong` of the previous app version did: it moved the edit time
  /// to the deletion.
  Future<void> deleteAsBefore(DateTime time, [String id = _song]) async {
    await delete(time, id);
    await (db.update(db.songs)..where((t) => t.id.equals(id))).write(
      SongsCompanion(editedAtMs: Value(time.millisecondsSinceEpoch + 321)),
    );
  }

  // ---- Notes ---------------------------------------------------------------

  Future<SongNotes> read([String id = _song]) async =>
      (await notes.getNotes(id)).getOrElse((f) => fail('$name: ${f.message}'));

  static String mark(Score score) =>
      score.sections.first.measures.first.events.first.id;

  /// The mark of this device's notes, null when it has none.
  Future<String?> marked([String id = _song]) async {
    final stored = (await read(id)).stored;
    return stored == null ? null : mark(stored.score);
  }

  /// The mark of the other copy, null without a conflict.
  Future<String?> other([String id = _song]) async {
    final cloud = (await read(id)).cloud;
    return cloud == null ? null : mark(cloud.score);
  }

  /// Saves notes recognisable by [mark], as the notation editor will.
  Future<void> write(String mark, DateTime time, [String id = _song]) async {
    final current = await song(id);
    final chords = current.toScore();
    final basis = chordBasisOf(current);
    final saved = await notes.saveNotes(
      id,
      marking(chords, mark),
      expected: (await read(id)).stored?.revision,
      currentBasis: basis,
      writtenFor: basis,
    );
    final score = saved.getOrElse((f) => fail('$name: ${f.message}')).score;
    await (db.update(db.scores)..where((t) => t.id.equals(score.id))).write(
      ScoresCompanion(editedAtMs: Value(time.millisecondsSinceEpoch)),
    );
  }

  Future<void> keepMine([String id = _song]) => _resolve(id, true);

  Future<void> useCloud([String id = _song]) => _resolve(id, false);

  Future<void> _resolve(String id, bool mine) async {
    final result = await notes.resolveConflict(
      id,
      keepMine: mine,
      shown: await read(id),
    );
    expect(result.isRight(), isTrue, reason: '$name: $result');
  }

  Future<List<ScoreEntry>> scoreRows() =>
      (db.select(db.scores)..orderBy([(t) => OrderingTerm.asc(t.id)])).get();

  Future<List<String>> conflicts() async => [
    for (final record in await db.select(db.cacheRecords).get())
      if (record.recordKind == CacheKind.scoreConflict) record.recordId,
  ]..sort();

  /// Everything a sync could change on this device.
  Future<String> state() async => [
    ...await (db.select(
      db.songs,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get(),
    ...await scoreRows(),
    ...await db.select(db.cacheRecords).get(),
  ].join('\n');
}

/// [chords] with one event per measure, all carrying [mark].
Score marking(Score chords, String mark) => chords.copyWith(
  sections: [
    for (final section in chords.sections)
      section.copyWith(
        measures: [
          for (final measure in section.measures)
            measure.copyWith(
              events: [
                NoteEvent.rest(id: mark, rhythmicValue: RhythmicValue.whole),
              ],
            ),
        ],
      ),
  ],
);

/// The marks of the active cloud scores of [id].
List<String> cloudNotes(FakeSongBackend backend, [String id = _song]) => [
  for (final row in backend.scoresOf(id))
    (((((row['sections'] as List).first as Map)['measures'] as List).first
                    as Map)['events']
                as List)
            .first['id']
        as String,
];

String cloudLyric(FakeSongBackend backend, [String id = _song]) =>
    ((jsonDecode(backend.version(id)!['sections_json'] as String) as List).first
            as Map)['lyrics']
        as String;

/// Every device syncs three more times, and then once more: that last round
/// must write nothing, here or in the cloud.
Future<void> settle(List<Device> devices) async {
  for (var i = 0; i < 3; i++) {
    for (final device in devices) {
      await device.sync();
    }
  }
  final backend = devices.first.backend;
  final writes = backend.writes.length;
  final states = [for (final d in devices) await d.state()];
  for (final device in devices) {
    await device.sync();
  }
  expect(backend.writes.sublist(writes), isEmpty, reason: 'the last round');
  expect([for (final d in devices) await d.state()], states);
}

/// The one cloud row of [id] has the id every device would give its first
/// notes.
void expectOneRow(FakeSongBackend backend, List<String> marks) {
  expect(cloudNotes(backend), marks);
  expect(backend.scoresOf(_song).single['id'], firstNotesId(_song));
}

Future<void> expectEverywhere(
  List<Device> devices,
  String mark, {
  String? lyric,
}) async {
  expect(cloudNotes(devices.first.backend), [mark]);
  for (final device in devices) {
    expect(await device.marked(), mark, reason: device.name);
    expect(await device.conflicts(), isEmpty, reason: device.name);
    expect(await device.scoreRows(), hasLength(1), reason: device.name);
    if (lyric != null) {
      expect(await device.lyric(), lyric, reason: device.name);
    }
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late FakeSongBackend backend;

  setUp(() => backend = FakeSongBackend());

  Future<Device> device(String name, {String user = _me}) =>
      Device.start(backend, name, user: user);

  /// A song with the notes [mark] on every device of [names], all synced.
  Future<List<Device>> synced(List<String> names, {String? mark = 'n1'}) async {
    final devices = [for (final name in names) await device(name)];
    final first = devices.first;
    await first.addSong();
    if (mark != null) await first.write(mark, at(8, 30));
    for (final d in devices) {
      await d.sync();
    }
    return devices;
  }

  /// Another device's online fork: the cloud's notes have a random id.
  Future<void> randomCloudId() async {
    final row = backend.scoresOf(_song).single;
    row['id'] = const Uuid().v4();
  }

  group('a song created again', () {
    test('has its notes on both devices', () async {
      final [phone, ipad] = await synced(['phone', 'ipad']);

      await ipad.editLyric('fixed on the iPad', at(10));
      await phone.delete(at(10, 1));
      await phone.sync();
      await ipad.sync();
      await phone.sync();

      await settle([phone, ipad]);
      await expectEverywhere([phone, ipad], 'n1', lyric: 'fixed on the iPad');
    });

    test(
      'gets its notes back from a third device that alone has them',
      () async {
        final phone = await device('phone');
        final ipad = await device('ipad');
        final mac = await device('mac');
        await phone.addSong();
        await phone.sync();
        await ipad.sync();
        await phone.write('n1', at(8, 30));
        await phone.sync();
        await mac.sync();

        await ipad.editLyric('fixed on the iPad', at(10));
        await phone.delete(at(10, 1));
        await phone.sync();
        await ipad.sync();
        await mac.sync();
        await phone.sync();

        await settle([phone, ipad, mac]);
        await expectEverywhere(
          [phone, ipad, mac],
          'n1',
          lyric: 'fixed on the iPad',
        );
      },
    );

    test('has its notes when the app stopped between the version insert and '
        'the local write', () async {
      final [phone, ipad] = await synced(['phone', 'ipad']);

      await ipad.editLyric('fixed on the iPad', at(10));
      await phone.delete(at(10, 1));
      await phone.sync();
      backend.loseAnswer = (r) =>
          r.method == 'POST' && r.table == 'song_versions';
      expect((await ipad.trySync()).isOffline, isTrue);
      expect(backend.version(_song), isNotNull);
      backend.loseAnswer = null;
      await ipad.sync();
      await phone.sync();

      await settle([phone, ipad]);
      await expectEverywhere([phone, ipad], 'n1', lyric: 'fixed on the iPad');
    });

    for (final random in [false, true]) {
      final origin = random ? ', from an online fork' : '';

      /// The iPad holds the notes `n1`, the Mac the newer `n2`.
      Future<List<Device>> olderAndNewer() async {
        final phone = await device('phone');
        final ipad = await device('ipad');
        final mac = await device('mac');
        await phone.addSong();
        await phone.write('n1', at(8, 30));
        await phone.sync();
        if (random) await randomCloudId();
        await ipad.sync();
        await phone.sync();
        await phone.write('n2', at(9));
        await phone.sync();
        await mac.sync();
        expect(await ipad.marked(), 'n1');
        expect(await mac.marked(), 'n2');

        await ipad.editLyric('fixed on the iPad', at(10));
        await phone.delete(at(10, 1));
        await phone.sync();
        await ipad.sync();
        return [phone, ipad, mac];
      }

      test('from older notes: the third device keeps its newer ones and '
          'asks$origin', () async {
        final [phone, ipad, mac] = await olderAndNewer();

        await mac.sync();

        expect(await mac.marked(), 'n2');
        expect(await mac.other(), 'n1');
        await phone.sync();
        await settle([phone, ipad, mac]);
        expect(await mac.marked(), 'n2');
        expect(await mac.other(), 'n1');
        expectOneRow(backend, ['n1']);
        await mac.keepMine();
        await mac.sync();
        await ipad.sync();
        await phone.sync();
        await settle([phone, ipad, mac]);
        await expectEverywhere([phone, ipad, mac], 'n2');
        expectOneRow(backend, ['n2']);
      });

      test(
        'and edited after: the third device still keeps its own$origin',
        () async {
          final [phone, ipad, mac] = await olderAndNewer();
          await ipad.write('n3', at(11));
          await ipad.sync();

          await mac.sync();

          expect(await mac.marked(), 'n2');
          expect(await mac.other(), 'n3');
          await mac.useCloud();
          await phone.sync();
          await settle([phone, ipad, mac]);
          await expectEverywhere([phone, ipad, mac], 'n3');
          expectOneRow(backend, ['n3']);
        },
      );

      test('with the same notes everywhere asks nothing$origin', () async {
        final phone = await device('phone');
        final ipad = await device('ipad');
        final mac = await device('mac');
        await phone.addSong();
        await phone.write('n1', at(8, 30));
        await phone.sync();
        if (random) await randomCloudId();
        for (final d in [ipad, phone, mac]) {
          await d.sync();
        }

        await ipad.editLyric('fixed on the iPad', at(10));
        await phone.delete(at(10, 1));
        await phone.sync();
        await ipad.sync();
        await mac.sync();
        await phone.sync();

        await settle([phone, ipad, mac]);
        await expectEverywhere([phone, ipad, mac], 'n1');
        expectOneRow(backend, ['n1']);
      });
    }
  });

  group('delete against newer notes', () {
    test('notes written after the deletion keep the song', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await ipad.delete(at(10));
      await phone.write('n2', at(10, 5));
      await phone.sync();

      await ipad.sync();
      await ipad.sync();
      await phone.sync();

      await settle([ipad, phone]);
      await expectEverywhere([ipad, phone], 'n2');
    });

    test('a lyric edited before the deletion reaches the cloud', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await ipad.editLyric('before the delete', at(9, 55));
      await ipad.delete(at(10));
      await phone.write('n2', at(10, 5));
      await phone.sync();

      await ipad.sync();
      await ipad.sync();
      await phone.sync();

      await settle([ipad, phone]);
      expect(cloudLyric(backend), 'before the delete');
      await expectEverywhere([ipad, phone], 'n2', lyric: 'before the delete');
    });

    test('a plain delete still deletes everywhere', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await ipad.delete(at(10));

      await ipad.sync();
      await phone.sync();

      await settle([ipad, phone]);
      expect(backend.version(_song), isNull);
      for (final d in [ipad, phone]) {
        expect(await d.has(), isFalse);
        expect(await d.scoreRows(), isEmpty);
      }
    });

    /// The phone edits a lyric at 9:50 offline, the iPad deletes at 10:00
    /// offline, the Mac writes notes at 10:05 and syncs.
    Future<List<Device>> keptByNotes({
      Future<void> Function(List<Device> devices)? meanwhile,
      bool asBefore = false,
    }) async {
      final devices = await synced(['phone', 'ipad', 'mac']);
      final [phone, ipad, mac] = devices;
      await meanwhile?.call(devices);
      await phone.editLyric('the 9:50 lyric', at(9, 50));
      if (asBefore) {
        await ipad.deleteAsBefore(at(10));
      } else {
        await ipad.delete(at(10));
      }
      await mac.write('n2', at(10, 5));
      await mac.sync();

      await ipad.sync();
      await ipad.sync();
      await phone.sync();
      await mac.sync();
      return devices;
    }

    for (final asBefore in [false, true]) {
      final how = asBefore ? ' by the previous version' : '';

      test('kept by its notes, the song takes no edit time from a '
          'delete$how', () async {
        final devices = await keptByNotes(asBefore: asBefore);

        await settle(devices);
        expect(cloudLyric(backend), 'the 9:50 lyric');
        await expectEverywhere(devices, 'n2', lyric: 'the 9:50 lyric');
      });
    }

    test('nor when the song changed in the cloud: its own later lyric '
        'stays', () async {
      final devices = await keptByNotes(
        meanwhile: (devices) async {
          await devices[2].editKey('D', at(9, 40));
          await devices[2].sync();
          await devices[0].sync();
          // Not the iPad: the stamp it knows is the old one.
          await devices[1].editLyric('the 9:55 lyric', at(9, 55));
        },
      );

      await settle(devices);
      expect(cloudLyric(backend), 'the 9:55 lyric');
      await expectEverywhere(devices, 'n2', lyric: 'the 9:55 lyric');
    });

    test('a later lyric wins after a delete by the previous version', () async {
      final devices = await keptByNotes(
        asBefore: true,
        meanwhile: (devices) async {
          await devices[1].editLyric('the 9:55 lyric', at(9, 55));
        },
      );

      await settle(devices);
      expect(cloudLyric(backend), 'the 9:55 lyric');
      await expectEverywhere(devices, 'n2', lyric: 'the 9:55 lyric');
    });

    test('a plain delete by the previous version still deletes', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await ipad.deleteAsBefore(at(10));

      await ipad.sync();
      await phone.sync();

      await settle([ipad, phone]);
      expect(backend.version(_song), isNull);
      expect(await phone.has(), isFalse);
    });

    test('a song deleted during its own push is gone after the next', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await ipad.editLyric('on its way', at(9));
      backend.before = (r) async {
        if (r.method == 'PATCH' && r.table == 'song_versions') {
          backend.before = null;
          await ipad.delete(at(10));
        }
      };

      await ipad.sync();
      expect(await ipad.has(), isFalse);
      await ipad.sync();
      await phone.sync();

      await settle([ipad, phone]);
      expect(backend.version(_song), isNull);
      expect(await ipad.has(), isFalse);
      expect(await phone.has(), isFalse);
    });

    test(
      'a song with an undecided conflict elsewhere comes back once',
      () async {
        final [ipad, phone] = await synced(['ipad', 'phone']);
        await phone.write('n2', at(9));
        await ipad.write('n3', at(9, 1));
        await ipad.sync();
        await phone.sync();
        expect(await phone.other(), 'n3');

        await ipad.delete(at(10));
        await ipad.sync();
        await phone.sync();
        await phone.sync();
        await ipad.sync();

        expect(await ipad.has(), isTrue);
        expect(await ipad.marked(), 'n2');
        await settle([ipad, phone]);
        await ipad.delete(at(11));
        await ipad.sync();
        await phone.sync();
        await settle([ipad, phone]);
        expect(backend.version(_song), isNull);
        expect(await ipad.has(), isFalse);
        expect(await phone.has(), isFalse);
        expect(await phone.conflicts(), isEmpty);
      },
    );

    test('kept when nothing else is pulled, the list shows it', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await ipad.delete(at(10));
      // Kept by a newer song edit: the notes are the same everywhere, so
      // the pull has nothing to download.
      await phone.editLyric('after the delete', at(10, 5));
      await phone.sync();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(ipad.db),
          songRepositoryProvider.overrideWithValue(ipad.songs),
          cloudSyncServiceProvider.overrideWithValue(ipad.service),
        ],
      );
      addTearDown(container.dispose);
      container.listen(repertoireProvider, (_, _) {});
      expect(await container.read(repertoireProvider.future), isEmpty);

      await container.read(cloudSyncProvider.notifier).triggerSync();

      expect(ipad.backend.version(_song), isNotNull);
      final listed = await container.read(repertoireProvider.future);
      expect([for (final s in listed) s.id], [_song]);
    });
  });

  group('conflicts end', () {
    /// Two devices edited the notes; [first] synced first.
    Future<List<Device>> edited() async {
      final devices = await synced(['one', 'two']);
      final [one, two] = devices;
      await one.write('mine-one', at(9));
      await two.write('mine-two', at(9, 1));
      await one.sync();
      await two.sync();
      return devices;
    }

    test('both copies survive until the user chooses', () async {
      final [one, two] = await edited();

      await settle([one, two]);

      expect(await one.marked(), 'mine-one');
      expect(await two.marked(), 'mine-two');
      expect(await two.other(), 'mine-one');
      expect(cloudNotes(backend), ['mine-one']);
    });

    test('with this device\'s notes, everywhere', () async {
      final [one, two] = await edited();

      await two.keepMine();
      await two.sync();
      await one.sync();

      await settle([one, two]);
      await expectEverywhere([one, two], 'mine-two');
    });

    test('keeping mine dates it later than both copies', () async {
      final [one, two] = await synced(['one', 'two']);
      // A device whose clock runs far ahead.
      await one.write('mine-one', DateTime(2040));
      await two.write('mine-two', at(9, 1));
      await one.sync();
      await two.sync();

      await two.keepMine();
      await two.sync();

      expect(
        DateTime.parse(backend.scoresOf(_song).single['edited_at'] as String)
            .isAfter(DateTime(2040)),
        isTrue,
      );
    });

    test('with the cloud copy, everywhere', () async {
      final [one, two] = await edited();

      await two.useCloud();

      await settle([one, two]);
      await expectEverywhere([one, two], 'mine-one');
    });

    test('the other way round, when the second syncs first', () async {
      final [one, two] = await synced(['one', 'two']);
      await one.write('mine-one', at(9));
      await two.write('mine-two', at(9, 1));
      await two.sync();
      await one.sync();
      expect(await one.marked(), 'mine-one');
      expect(await one.other(), 'mine-two');

      await one.keepMine();
      await one.sync();
      await two.sync();

      await settle([one, two]);
      await expectEverywhere([one, two], 'mine-one');
    });

    test(
      'a fourth device that decides later, and three that all edited',
      () async {
        final devices = await synced(['one', 'two', 'three', 'four']);
        final [one, two, three, four] = devices;
        await one.write('e1', at(9));
        await two.write('e2', at(9, 1));
        await three.write('e3', at(9, 2));
        await four.write('e4', at(9, 3));
        for (final d in devices) {
          await d.sync();
        }
        await two.keepMine();
        await two.sync();
        await three.sync();
        await three.useCloud();
        await one.sync();

        // Four decides last, over what the cloud has by then.
        await four.sync();
        expect(await four.marked(), 'e4');
        expect(await four.other(), 'e2');
        await four.useCloud();

        await settle(devices);
        await expectEverywhere(devices, 'e2');
      },
    );

    test('an undecided one is not downloaded again', () async {
      final [_, two] = await edited();
      backend.log.clear();

      await two.sync();

      // Stamps are listed; no row is asked for by id.
      final reads = backend.log.where((l) => l.startsWith('GET scores?'));
      expect(reads, isNotEmpty);
      expect(reads.where(RegExp(r'[?&]id=in').hasMatch), isEmpty);
    });

    test('a newer cloud copy replaces the recorded one', () async {
      final [one, two] = await edited();
      await one.write('newer', at(9, 30));
      await one.sync();

      final shown = await two.read();
      await two.sync();

      expect(await two.other(), 'newer');
      // The copy that was on screen is gone: nothing is decided over it.
      final refused = await two.notes.resolveConflict(
        _song,
        keepMine: false,
        shown: shown,
      );
      expect(
        refused.getLeft().toNullable()?.errorCode,
        BackendErrorCode.notesChanged,
      );
      expect(await two.marked(), 'mine-two');
      expect(await two.conflicts(), [_song]);
    });

    test('notes saved while the banner was up are not thrown away', () async {
      final [_, two] = await edited();
      final shown = await two.read();
      await two.write('typed since', at(9, 40));

      final refused = await two.notes.resolveConflict(
        _song,
        keepMine: false,
        shown: shown,
      );

      expect(
        refused.getLeft().toNullable()?.errorCode,
        BackendErrorCode.notesChanged,
      );
      expect(await two.marked(), 'typed since');
    });

    test('the count of songs to decide follows them', () async {
      final [_, two] = await edited();

      expect(await two.notes.watchConflictCount().first, 1);
      await two.useCloud();
      expect(await two.notes.watchConflictCount().first, 0);
    });

    test(
      'a conflict ends when the same notes are saved on both sides',
      () async {
        final [one, two] = await edited();
        await one.write('mine-two', at(9, 30));
        await one.sync();

        await two.sync();

        expect(await two.conflicts(), isEmpty);
        await settle([one, two]);
        await expectEverywhere([one, two], 'mine-two');
      },
    );
  });

  group('a shared device', () {
    /// Ana (the first account) edits notes offline on a song of the band and
    /// signs out; Ben signs in and syncs.
    Future<(Device, Device)> handedOver() async {
      backend.orgs[_me] = [_org];
      backend.orgs[_ben] = [_org];
      final [mine, band] = await synced(['ana-phone', 'band-ipad']);
      backend.publish(_song, _org);
      await band.write('ana-offline', at(9));
      await band.signOut();
      await band.signIn(_ben);
      await band.sync();
      return (mine, band);
    }

    test('shows Ana\'s notes to nobody else and keeps them', () async {
      final (phone, band) = await handedOver();

      expect(await band.has(), isTrue);
      expect(await band.conflicts(), isEmpty);
      // The notes Ana's account synced before editing are hers too.
      expect(await band.marked(), isNull);
      final fork = await band.notes.getScoreBySongId(_song);
      expect(fork.getOrElse((f) => fail('$f')), isNull);
      final refused = await band.notes.resolveConflict(
        _song,
        keepMine: false,
        shown: await band.read(),
      );
      expect(
        refused.getLeft().toNullable()?.errorCode,
        BackendErrorCode.notOwner,
      );
      expect(cloudNotes(backend), ['n1']);

      // The song leaves the repertoire and Ben syncs.
      backend.unpublish(_song);
      await band.sync();
      expect(await band.has(), isFalse);
      expect(await band.scoreRows(), hasLength(1));

      await band.signOut();
      await band.signIn(_me);
      await band.sync();
      await band.sync();

      expect(await band.marked(), 'ana-offline');
      await settle([phone, band]);
      await expectEverywhere([phone, band], 'ana-offline');
    });

    test(
      'records nothing for Ben when the cloud changes under Ana\'s notes',
      () async {
        final (phone, band) = await handedOver();
        await phone.write('ana-phone', at(9, 30));
        await phone.sync();

        await band.sync();

        expect(await band.conflicts(), isEmpty);
        final row = (await band.scoreRows()).single;
        expect(row.isDirty, isTrue);
        expect(Device.mark(_notesOf(band, row)), 'ana-offline');
        // Nor does Ben's device claim to have looked for them.
        expect((await band.read()).mayBeMissing, isTrue);
      },
    );

    test('asks Ana when the cloud changed meanwhile', () async {
      final (phone, band) = await handedOver();
      backend.unpublish(_song);
      await band.sync();
      await phone.write('ana-phone', at(9, 30));
      await phone.sync();

      await band.signOut();
      await band.signIn(_me);
      await band.sync();
      await band.sync();

      expect(await band.marked(), 'ana-offline');
      expect(await band.other(), 'ana-phone');
      await settle([phone, band]);
    });

    test('keeps the undecided copy through sign-outs', () async {
      backend.orgs[_me] = [_org];
      backend.orgs[_ben] = [_org];
      final [phone, band] = await synced(['phone', 'band-ipad']);
      await phone.write('cloud-copy', at(9));
      await band.write('local-copy', at(9, 1));
      await phone.sync();
      await band.sync();

      await band.signOut();
      await band.signIn(_ben);
      await band.sync();
      expect(await band.notes.watchConflictCount().first, 0);
      await band.signOut();
      await band.signIn(_me);

      expect(await band.other(), 'cloud-copy');
      expect(await band.marked(), 'local-copy');
    });
  });

  group('a shared device, the song deleted elsewhere', () {
    /// Ana saves notes offline on the band iPad and signs out; Ben signs in and
    /// syncs while the song is still in the cloud; then Ana's phone deletes it.
    Future<(Device, Device)> deletedBehind({
      DateTime? notesAt,
      bool benSyncsAgain = true,
      bool conflict = false,
      Future<void> Function(Device phone, Device band)? meanwhile,
    }) async {
      backend.orgs[_me] = [_org];
      backend.orgs[_ben] = [_org];
      final [phone, band] = await synced(['ana-phone', 'band-ipad']);
      backend.publish(_song, _org);
      backend.touch(backend.version(_song)!, {'visibility': 'organizations'});
      await phone.sync();
      await band.sync();
      if (conflict) await phone.write('ana-cloud', at(8, 45));
      await band.write('ana-offline', notesAt ?? at(10, 5));
      if (conflict) {
        await phone.sync();
        await band.sync();
        expect(await band.conflicts(), [_song]);
      }
      await band.signOut();
      await band.signIn(_ben);
      await band.sync();
      await meanwhile?.call(phone, band);
      await phone.delete(at(10));
      await phone.sync();
      expect(backend.version(_song), isNull);
      if (benSyncsAgain) await band.sync();
      return (phone, band);
    }

    Future<void> backToAna(Device band) async {
      await band.signOut();
      await band.signIn(_me);
      for (var i = 0; i < 3; i++) {
        await band.sync();
      }
    }

    /// The song rows on [device], whoever they belong to.
    Future<List<String?>> holders(Device device) async => [
      for (final row in await device.db.select(device.db.songs).get())
        if (row.id == _song) row.accountId,
    ];

    for (final benSyncsAgain in [true, false]) {
      final ben = benSyncsAgain ? 'Ben synced again' : 'Ben never syncs again';
      for (final (side, time) in [('after', at(10, 5)), ('before', at(9))]) {
        test('notes saved $side the deletion are still Ana\'s when '
            '$ben', () async {
          final (phone, band) = await deletedBehind(
            notesAt: time,
            benSyncsAgain: benSyncsAgain,
          );

          await backToAna(band);

          expect(await band.has(), isTrue);
          expect(await band.marked(), 'ana-offline');
          expect(cloudNotes(backend), ['ana-offline']);
          expect(backend.version(_song)!['visibility'], 'private');
          await settle([band, phone]);
          await expectEverywhere([band, phone], 'ana-offline');
        });
      }
    }

    test('it leaves Ben\'s lists, search, song and notes', () async {
      final (_, band) = await deletedBehind(
        // Left from a time Ben could see the notes: it goes with the song.
        meanwhile: (_, band) => band.db
            .into(band.db.cacheRecords)
            .insertOnConflictUpdate(
              CacheRecordsCompanion.insert(
                accountId: _ben,
                recordKind: CacheKind.scoresChecked,
                recordId: _song,
                json: '{}',
              ),
            ),
      );

      expect(await band.has(), isFalse);
      expect((await band.songs.getAllSongs()).getOrElse((f) => []), isEmpty);
      expect(
        (await band.songs.searchSongs('song')).getOrElse((f) => []),
        isEmpty,
      );
      expect(await band.songs.watchAllSongs().first, isEmpty);
      final notes = await band.notes.getScoreBySongId(_song);
      expect(notes.getOrElse((f) => fail('$f')), isNull);
      // Only the notes the cloud never had stay.
      final rows = await band.scoreRows();
      expect(rows.map((r) => r.isDirty), [true]);
      expect(await holders(band), [_me]);
      expect(
        (await band.db.select(band.db.cacheRecords).get()).where(
          (r) => r.accountId == _ben && r.recordId == _song,
        ),
        isEmpty,
      );
      await settle([band]);
    });

    test(
      'an import of its id is refused; the rest of the file comes in',
      () async {
        final (_, band) = await deletedBehind();
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(band.db),
            songRepositoryProvider.overrideWithValue(band.songs),
          ],
        );
        addTearDown(container.dispose);
        container.listen(repertoireProvider, (_, _) {});
        await container.read(repertoireProvider.future);
        Song file(String id, String title) => Song(
          id: id,
          title: title,
          artist: 'A',
          key: 'D',
          tempo: 100,
          sections: const [],
          createdAt: at(11),
          updatedAt: at(11),
        );
        final held = await band.state();

        final outcome = await container
            .read(repertoireProvider.notifier)
            .importSongs([file(_song, 'Taken')]);

        expect(outcome.saved, 0);
        expect(outcome.failure?.errorCode, BackendErrorCode.notOwner);
        expect(await band.state(), held);

        final both = await container
            .read(repertoireProvider.notifier)
            .importSongs([file(_song, 'Taken'), file(_song2, 'Free')]);

        expect(both.saved, 1);
        expect([for (final s in both.unsaved) s.title], ['Taken']);
        final listed = (await band.songs.getAllSongs()).getOrElse((f) => []);
        expect([for (final s in listed) s.title], ['Free']);
      },
    );

    test('Ben\'s setlist keeps its entry and still goes up', () async {
      late DriftSetlistRepository setlists;
      const list = 'cccccccc-0000-4000-8000-000000000001';
      final (_, band) = await deletedBehind(
        benSyncsAgain: false,
        meanwhile: (_, band) async {
          setlists = DriftSetlistRepository(band.db, session: band.session);
          final saved = await setlists.saveSetlist(
            Setlist(
              id: list,
              title: 'Gig',
              items: const [
                SetlistItem(
                  id: 'dddddddd-0000-4000-8000-000000000001',
                  songId: _song,
                  orderIndex: 0,
                ),
              ],
              createdAt: at(9),
              updatedAt: at(9),
            ),
          );
          expect(saved.isRight(), isTrue, reason: '$saved');
          await band.sync();
          expect(backend.rows('setlist_items').single['version_id'], _song);
        },
      );
      await band.sync();

      final stored = (await setlists.getSetlistById(list))
          .getOrElse((f) => fail('$f'));
      await setlists.saveSetlist(stored.copyWith(title: 'Gig, renamed'));
      await band.sync();

      expect(backend.rows('setlists').single['title'], 'Gig, renamed');
      expect(backend.rows('setlist_items').single['version_id'], isNull);
    });

    test(
      'a conflict recorded for Ana ends, with this device\'s notes',
      () async {
        final (phone, band) = await deletedBehind(conflict: true);

        await backToAna(band);

        expect(await band.conflicts(), isEmpty);
        expect(await band.marked(), 'ana-offline');
        await settle([band, phone]);
        await expectEverywhere([band, phone], 'ana-offline');
      },
    );

    test('Ben\'s own unsynced notes are untouched', () async {
      final (_, band) = await deletedBehind(
        meanwhile: (_, band) async {
          await band.addSong(_song2);
          await band.write('bens', at(9, 30), _song2);
        },
      );

      expect(await band.marked(_song2), 'bens');
      await settle([band]);
      expect(cloudNotes(backend, _song2), ['bens']);
      expect(backend.version(_song2)!['owner_id'], _ben);
      await backToAna(band);
      expect(await band.has(), isTrue);
      expect(await band.marked(), 'ana-offline');
      expect(backend.version(_song2)!['owner_id'], _ben);
      expect(cloudNotes(backend, _song2), ['bens']);
    });

    test('when Ana never comes back, Ben sees nothing and nothing '
        'breaks', () async {
      final (phone, band) = await deletedBehind();

      await settle([band, phone]);

      expect(await band.has(), isFalse);
      expect(await band.notes.watchConflictCount().first, 0);
      expect(backend.version(_song), isNull);
      expect(await band.scoreRows(), hasLength(1));
    });

    for (final benSyncsAgain in [true, false]) {
      final ben = benSyncsAgain ? 'Ben synced again' : 'Ben never syncs again';
      test('without unsent notes the song stays deleted when $ben', () async {
        backend.orgs[_me] = [_org];
        backend.orgs[_ben] = [_org];
        final [phone, band] = await synced(['ana-phone', 'band-ipad']);
        backend.publish(_song, _org);
        await band.signOut();
        await band.signIn(_ben);
        await band.sync();
        await phone.delete(at(10));
        await phone.sync();
        if (benSyncsAgain) {
          await band.sync();
          expect(await holders(band), isEmpty);
          expect(await band.scoreRows(), isEmpty);
        }

        await backToAna(band);

        expect(backend.version(_song), isNull);
        expect(await band.has(), isFalse);
      });
    }

    test('a link to a song another account holds stays in Ben\'s '
        'setlist', () async {
      backend.orgs[_me] = [_org];
      backend.orgs[_ben] = [_org];
      final [_, band] = await synced(['ana-phone', 'band-ipad']);
      backend.publish(_song, _org);
      await band.signOut();
      await band.signIn(_ben);
      await band.sync();
      final setlists = DriftSetlistRepository(band.db, session: band.session);
      const list = 'cccccccc-0000-4000-8000-000000000002';
      await setlists.saveSetlist(
        Setlist(
          id: list,
          title: 'Gig',
          items: const [
            SetlistItem(
              id: 'dddddddd-0000-4000-8000-000000000002',
              songId: _song,
              orderIndex: 0,
            ),
          ],
          createdAt: at(9),
          updatedAt: at(9),
        ),
      );
      await band.sync();
      await band.signOut();
      await band.signIn(_me);
      await band.sync();
      await band.signOut();
      await band.signIn(_ben);
      expect(await holders(band), [_me]);
      final stored = (await setlists.getSetlistById(list))
          .getOrElse((f) => fail('$f'));
      await setlists.saveSetlist(stored.copyWith(title: 'Gig, renamed'));

      await band.sync();

      expect(backend.rows('setlists').single['title'], 'Gig, renamed');
      expect(backend.rows('setlist_items').single['version_id'], _song);
    });

    for (final organization in [null, _org]) {
      final kind = organization == null ? 'a personal' : 'a band';

      Future<void> makeSetlist(Device device) async {
        final saved =
            await DriftSetlistRepository(
              device.db,
              session: device.session,
              canAdministerOrganization: (_) => true,
            ).saveSetlist(
              Setlist(
                id: 'cccccccc-0000-4000-8000-000000000003',
                title: 'Gig',
                organizationId: organization,
                items: const [
                  SetlistItem(
                    id: 'dddddddd-0000-4000-8000-000000000003',
                    songId: _song,
                    orderIndex: 0,
                  ),
                ],
                createdAt: at(9),
                updatedAt: at(9),
              ),
            );
        expect(saved.isRight(), isTrue, reason: '$saved');
      }

      /// The band iPad with a setlist [maker] made offline; the other account
      /// has synced since, so it holds the song.
      Future<Device> heldByTheOther(String maker) async {
        backend.orgs[_me] = [_org];
        backend.orgs[_ben] = [_org];
        final [_, band] = await synced(['ana-phone', 'band-ipad']);
        backend.publish(_song, _org);
        final other = maker == _me ? _ben : _me;
        if (maker == _ben) {
          await band.signOut();
          await band.signIn(_ben);
          await band.sync();
        }
        await makeSetlist(band);
        await band.signOut();
        await band.signIn(other);
        await band.sync();
        await band.signOut();
        await band.signIn(maker);
        expect(await holders(band), [other]);
        return band;
      }

      for (final (name, maker) in [('Ana', _me), ('Ben', _ben)]) {
        test('$kind setlist $name made goes up with its song while the other '
            'account holds it', () async {
          final band = await heldByTheOther(maker);

          await band.sync();

          final item = backend.rows('setlist_items').single;
          expect(item['version_id'], _song);
          expect(item['title_snapshot'], 'Song $_song');
        });

        test('$kind setlist $name made waits when the cloud cannot be '
            'asked', () async {
          final band = await heldByTheOther(maker);
          // What the cloud can link: the repertoire for a band setlist, the
          // versions this account sees for a personal one.
          final (table, column) = organization == null
              ? ('song_versions', 'id')
              : ('organization_repertoire', 'version_id');
          backend.error = (r) =>
              r.table == table &&
                  r.url.queryParameters['select'] == column &&
                  (r.url.queryParameters[column] ?? '').startsWith('in.')
              ? const BackendError(500, 'XX000', 'boom')
              : null;

          final result = await band.trySync();

          expect(result.errorMessage, isNotNull);
          expect(backend.rows('setlist_items'), isEmpty);
          backend.error = null;
          await band.sync();
          expect(backend.rows('setlist_items').single['version_id'], _song);
        });
      }
    }

    test('a deactivated account does not take a hidden song for one it is not '
        'shown', () async {
      backend.orgs[_me] = [_org];
      backend.orgs[_ben] = [_org];
      final [_, band] = await synced(['ana-phone', 'band-ipad']);
      backend.publish(_song, _org);
      await band.signOut();
      await band.signIn(_ben);
      await band.sync();
      final setlists = DriftSetlistRepository(band.db, session: band.session);
      await setlists.saveSetlist(
        Setlist(
          id: 'cccccccc-0000-4000-8000-000000000004',
          title: 'Gig',
          items: const [
            SetlistItem(
              id: 'dddddddd-0000-4000-8000-000000000004',
              songId: _song,
              orderIndex: 0,
            ),
          ],
          createdAt: at(9),
          updatedAt: at(9),
        ),
      );
      await band.signOut();
      await band.signIn(_me);
      await band.sync();
      await band.signOut();
      await band.signIn(_ben);
      backend.rows('profiles').add({'id': _ben, 'deactivated_at': null});
      backend.before = (r) {
        if (r.table == 'song_versions' &&
            r.url.queryParameters['select'] == 'id') {
          backend.rows('profiles').single['deactivated_at'] = 'now';
          backend.unpublish(_song);
        }
      };

      final result = await band.trySync();

      expect(result.accountUnavailable, isTrue);
      expect(backend.rows('setlist_items'), isEmpty);
    });

    test('Ben opens the public song from Discover, and Ana still gets it and '
        'her notes back', () async {
      backend.orgs[_me] = [_org];
      backend.orgs[_ben] = [_org];
      final [phone, band] = await synced(['ana-phone', 'band-ipad']);
      backend.publish(_song, _org);
      backend.touch(backend.version(_song)!, {'visibility': 'public'});
      await band.sync();
      await band.write('ana-offline', at(9));
      await band.signOut();
      await band.signIn(_ben);
      await band.sync();
      backend.unpublish(_song);
      await band.sync();
      expect(await band.has(), isFalse);

      final sharing = SongSharingRepositoryImpl(
        remote: SupabaseSongSharingRemoteDataSource(() => band.client),
        db: band.db,
        session: band.session,
        songs: band.songs,
        scores: band.notes,
      );
      final opened = await sharing.openVersion(_song);

      expect(opened.isRight(), isTrue, reason: '$opened');
      expect(await band.has(), isTrue);
      expect(await band.marked(), isNull);

      await backToAna(band);
      expect(await band.has(), isTrue);
      expect(await band.marked(), 'ana-offline');
      expect(backend.version(_song)!['visibility'], 'public');
      await settle([band, phone]);
      await expectEverywhere([band, phone], 'ana-offline');
    });

    test('a public song handed back and edited offline is shown public '
        'again', () async {
      backend.orgs[_me] = [_org];
      backend.orgs[_ben] = [_org];
      final [phone, band] = await synced(['ana-phone', 'band-ipad']);
      backend.publish(_song, _org);
      backend.touch(backend.version(_song)!, {'visibility': 'public'});
      await band.sync();
      await band.write('ana-offline', at(9));
      await band.signOut();
      await band.signIn(_ben);
      await band.sync();
      backend.unpublish(_song);
      await band.sync();
      await band.signOut();
      await band.signIn(_me);
      await band.editLyric('fixed offline', at(10));

      await band.sync();

      expect((await band.song()).visibility.name, 'public');
      expect(await band.lyric(), 'fixed offline');
      expect(cloudLyric(backend), 'fixed offline');
      expect(backend.version(_song)!['visibility'], 'public');
      final writes = backend.writes.length;
      final state = await band.state();
      await band.sync();
      expect(backend.writes.sublist(writes), isEmpty);
      expect(await band.state(), state);
      await settle([band, phone]);
    });

    test('a deactivated owner takes nothing back', () async {
      final (_, band) = await deletedBehind(benSyncsAgain: false);
      await band.signOut();
      await band.signIn(_me);
      backend.rows('profiles').add({'id': _me, 'deactivated_at': null});
      final before = await band.state();
      backend.before = (r) {
        if (r.table == 'song_versions') {
          backend.rows('profiles').single['deactivated_at'] = 'now';
        }
      };

      final result = await band.trySync();

      expect(result.accountUnavailable, isTrue);
      expect(await band.state(), before);
    });

    test('a song still in the cloud is given back as it is there', () async {
      backend.orgs[_me] = [_org];
      backend.orgs[_ben] = [_org];
      final [_, band] = await synced(['ana-phone', 'band-ipad']);
      backend.publish(_song, _org);
      backend.touch(backend.version(_song)!, {'visibility': 'organizations'});
      backend.rows('version_shares').add({
        'version_id': _song,
        'organization_id': _org,
      });
      await band.sync();
      await band.write('ana-offline', at(9));
      await band.signOut();
      await band.signIn(_ben);
      await band.sync();
      backend.unpublish(_song);
      await band.sync();
      final cloud = {...backend.version(_song)!};

      await backToAna(band);

      expect(backend.version(_song), cloud);
      final song = await band.song();
      expect(song.visibility.name, 'organizations');
      expect(song.sharedOrganizationIds, [_org]);
      expect(await band.marked(), 'ana-offline');
    });

    test('nor one that Ben\'s device never stopped seeing', () async {
      backend.orgs[_me] = [_org];
      backend.orgs[_ben] = [_org];
      final [_, band] = await synced(['ana-phone', 'band-ipad']);
      backend.publish(_song, _org);
      await band.write('ana-offline', at(9));
      await band.signOut();
      await band.signIn(_ben);
      await band.sync();
      final cloud = {...backend.version(_song)!};

      await backToAna(band);

      expect(backend.version(_song), cloud);
      expect(cloudNotes(backend), ['ana-offline']);
    });

    test('Ana sees no conflict of a copy that is Ben\'s', () async {
      backend.orgs[_me] = [_org];
      backend.orgs[_ben] = [_org];
      final [phone, band] = await synced(['phone', 'band-ipad']);
      backend.publish(_song, _org);
      await phone.write('cloud-copy', at(9));
      await band.write('local-copy', at(9, 1));
      await phone.sync();
      await band.sync();
      await band.signOut();
      await band.signIn(_ben);
      await band.sync();
      await band.signOut();
      await band.signIn(_me);

      expect(await band.other(), isNull);
      await band.sync();
      expect(await band.other(), 'cloud-copy');
    });
  });

  group('a kept song', () {
    test('brings the other edit in the same sync, before an edit made '
        'here', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await ipad.delete(at(10));
      await phone.editKey('E', at(10, 5));
      await phone.sync();

      await ipad.sync();

      expect((await ipad.song()).key, 'E');
      await ipad.editLyric('a fixed word', at(10, 15));
      await ipad.sync();
      await phone.sync();
      await settle([ipad, phone]);
      expect((await phone.song()).key, 'E');
      expect(await phone.lyric(), 'a fixed word');
    });
  });

  group('the stamp of a song push', () {
    test('is its own, not that of a write that follows', () async {
      final [ipad] = await synced(['ipad']);
      await ipad.editLyric('from here', at(9));
      var sent = false;
      backend.before = (r) {
        if (sent) {
          final row = backend.version(_song)!;
          backend.touch(row, {
            'sections_json': (row['sections_json'] as String).replaceFirst(
              'from here',
              'from elsewhere',
            ),
            'edited_at': at(9, 30).toUtc().toIso8601String(),
          });
          sent = false;
          backend.before = null;
        }
        if (r.method == 'PATCH' && r.table == 'song_versions') sent = true;
      };

      await ipad.sync();
      await ipad.sync();

      expect(cloudLyric(backend), 'from elsewhere');
      expect(await ipad.lyric(), 'from elsewhere');
    });

    test('of a version gone meanwhile leaves the edit to be sent', () async {
      final [ipad] = await synced(['ipad']);
      await ipad.editLyric('from here', at(9));
      backend.before = (r) {
        if (r.method == 'PATCH' && r.table == 'song_versions') {
          backend.before = null;
          backend.rows('song_versions').clear();
          backend.rows('scores').clear();
        }
      };

      final result = await ipad.trySync();

      expect(result.errorMessage, isNotNull);
      await ipad.sync();
      await ipad.sync();
      expect(cloudLyric(backend), 'from here');
      expect(cloudNotes(backend), ['n1']);
    });
  });

  group('changes made while notes are pushed or pulled', () {
    test('a choice made during the push stands', () async {
      final [ipad, phone] = await synced(['ipad', 'phone'], mark: null);
      await phone.write('n3', at(9));
      await ipad.write('n2', at(9, 1));
      await phone.sync();
      await ipad.sync();
      expect(await ipad.other(), 'n3');
      backend.rows('scores').clear();
      backend.before = (r) async {
        if (r.method == 'POST' && r.table == 'scores') {
          backend.before = null;
          await ipad.useCloud();
        }
      };

      await ipad.sync();

      // The upload of n2 was on its way: the device still knows it differs.
      expect(cloudNotes(backend), ['n2']);
      expect(await ipad.marked(), 'n3');
      expect(await ipad.other(), 'n2');
    });

    test('a song deleted during the pull does not come back', () async {
      final [ipad] = await synced(['ipad']);
      backend.rows('scores').clear();
      backend.before = (r) {
        if (r.url.queryParameters['select']?.contains('created_at') ?? false) {
          backend.before = null;
          backend.rows('song_versions').clear();
        }
      };

      await ipad.sync();
      await settle([ipad]);

      expect(backend.version(_song), isNull);
      expect(await ipad.has(), isFalse);
    });
  });

  group('a cloud copy that cannot be read', () {
    test('does not hide this device\'s notes, and is kept', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await phone.write('n3', at(9));
      await ipad.write('n2', at(9, 1));
      await phone.sync();
      await ipad.sync();
      final record =
          await (ipad.db.select(ipad.db.cacheRecords)
                ..where((t) => t.recordKind.equals(CacheKind.scoreConflict)))
              .getSingle();
      final broken = jsonEncode({
        ...jsonDecode(record.json) as Map<String, dynamic>,
        'time_signature': 'none',
        'sections': [
          {'measures': 'none'},
        ],
      });
      await (ipad.db.update(ipad.db.cacheRecords)
            ..where((t) => t.recordKind.equals(CacheKind.scoreConflict)))
          .write(CacheRecordsCompanion(json: Value(broken)));

      expect(await ipad.marked(), 'n2');
      expect(await ipad.other(), isNull);
      final watched = await ipad.notes.watchNotes(_song).first;
      expect(Device.mark(watched.stored!.score), 'n2');
      await ipad.sync();
      expect(await ipad.conflicts(), [_song]);
      expect(await ipad.marked(), 'n2');
    });
  });

  group('edits made during a sync', () {
    test(
      'a lyric saved while a removed song is being downloaded past',
      () async {
        final [ipad, phone] = await synced(['ipad', 'phone']);
        await phone.addSong(_song2);
        await phone.delete(at(10));
        await phone.sync();
        var saved = false;
        backend.before = (r) async {
          final wanted = r.url.queryParameters['id'] ?? '';
          if (!saved && r.table == 'song_versions' && wanted.contains(_song2)) {
            saved = true;
            await ipad.editLyric('typed during the sync', at(10, 1));
          }
        };

        await ipad.sync();

        expect(saved, isTrue);
        expect(await ipad.lyric(), 'typed during the sync');
        await ipad.sync();
        backend.before = null;
        expect(cloudLyric(backend), 'typed during the sync');
        await phone.sync();
        await settle([ipad, phone]);
        await expectEverywhere(
          [ipad, phone],
          'n1',
          lyric: 'typed during the sync',
        );
      },
    );

    test('deleting a song here with unsynced notes still removes it', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await ipad.write('unsent', at(9));
      await ipad.delete(at(10));

      await ipad.sync();
      await phone.sync();

      await settle([ipad, phone]);
      expect(await ipad.has(), isFalse);
      expect(await ipad.scoreRows(), isEmpty);
      expect(backend.version(_song), isNull);
    });

    test('a save during a push stays dirty and goes out next', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await ipad.write('sent', at(9));
      backend.before = (r) async {
        if (r.method == 'PATCH' && r.table == 'scores') {
          backend.before = null;
          await ipad.write('typed during the push', at(9, 1));
        }
      };

      await ipad.sync();

      expect((await ipad.scoreRows()).single.isDirty, isTrue);
      expect(cloudNotes(backend), ['sent']);
      await ipad.sync();
      expect(cloudNotes(backend), ['typed during the push']);
      expect(await ipad.conflicts(), isEmpty);
      await phone.sync();
      await settle([ipad, phone]);
    });

    test('a save while a first push reads the cloud survives', () async {
      final ipad = await device('ipad');
      await ipad.addSong();
      await ipad.sync();
      await (ipad.db.into(ipad.db.scores)).insert(await _oldRow(ipad, 'first'));
      var saved = false;
      backend.before = (r) async {
        if (!saved && r.method == 'GET' && r.table == 'scores') {
          saved = true;
          await ipad.write('typed meanwhile', at(9));
        }
      };

      await ipad.sync();

      backend.before = null;
      expect(saved, isTrue);
      expect(await ipad.marked(), 'typed meanwhile');
      expectOneRow(backend, ['typed meanwhile']);
      await settle([ipad]);
    });

    test('a save made while a removal checks the account survives', () async {
      final [ipad] = await synced(['ipad']);
      // Deleted in the cloud: the clean row is about to be removed.
      backend.touch(backend.scoresOf(_song).single, {
        'deleted_at': '2026-06-01T10:00:00Z',
      });
      var saved = false;
      backend.before = (r) async {
        final read = r.url.queryParameters['select']?.contains('created_at');
        if (read ?? false) {
          backend.before = (r) async {
            if (!saved && r.table == 'profiles') {
              saved = true;
              await ipad.write('typed meanwhile', at(10, 1));
            }
          };
        }
      };

      await ipad.sync();

      expect(saved, isTrue);
      expect(await ipad.marked(), 'typed meanwhile');
      await ipad.sync();
      expect(cloudNotes(backend), ['typed meanwhile']);
      await settle([ipad]);
    });
  });

  group('two first saves', () {
    for (final random in [false, true]) {
      test('collide${random ? ', one with a random local id' : ''}', () async {
        final [one, two] = await synced(['one', 'two'], mark: null);
        if (random) {
          // An offline fork's copy of the notes.
          await (one.db.into(one.db.scores))
              .insert(await _oldRow(one, 'from-one', id: const Uuid().v4()));
        } else {
          await one.write('from-one', at(9));
        }
        await two.write('from-two', at(9, 1));
        // Both read "no notes", then both insert.
        backend.before = (r) async {
          if (r.method == 'POST' && r.table == 'scores') {
            backend.before = null;
            await two.sync();
          }
        };

        await one.sync();
        await one.sync();

        expectOneRow(backend, ['from-two']);
        expect(await one.marked(), 'from-one');
        expect(await one.other(), 'from-two');
        await settle([one, two]);
        await one.keepMine();
        await one.sync();
        await two.sync();
        await settle([one, two]);
        await expectEverywhere([one, two], 'from-one');
      });
    }

    test('a new device that could not download them asks', () async {
      for (final random in [false, true]) {
        backend = FakeSongBackend();
        final [phone] = await synced(['phone']);
        if (random) await randomCloudId();
        final cloudId = backend.scoresOf(_song).single['id'];
        final ipad = await device('ipad');
        backend.error = (r) => r.table == 'scores' && r.method == 'GET'
            ? const BackendError(400, 'XX000', 'boom')
            : null;
        expect((await ipad.trySync()).isSuccess, isFalse);
        backend.error = null;
        expect((await ipad.read()).mayBeMissing, isTrue);
        await ipad.write('new-device', at(9));

        await ipad.sync();

        expect(await ipad.marked(), 'new-device');
        expect(await ipad.other(), 'n1');
        expect(cloudNotes(backend), ['n1']);
        expect(backend.scoresOf(_song).single['id'], cloudId);
        await settle([ipad, phone]);
        await ipad.keepMine();
        await ipad.sync();
        await phone.sync();
        await settle([ipad, phone]);
        await expectEverywhere([ipad, phone], 'new-device');
      }
    });
  });

  group('the time of an edit', () {
    test('goes up with notes that had another id, and keeps their song when '
        'deleted before', () async {
      final [ipad, phone] = await synced(['ipad', 'phone'], mark: null);
      await ipad.delete(at(10));
      // An offline fork's copy of the notes, re-keyed on its first upload.
      await (phone.db.into(phone.db.scores))
          .insert(await _oldRow(phone, 'forked', time: at(10, 5)));

      await phone.sync();

      expect(
        DateTime.parse(backend.scoresOf(_song).single['edited_at'] as String),
        at(10, 5).toUtc(),
      );
      await ipad.sync();
      await ipad.sync();
      await phone.sync();
      await settle([ipad, phone]);
      await expectEverywhere([ipad, phone], 'forked');
    });
  });

  group('writes of others', () {
    test('between our read and our update nothing is overwritten', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await phone.write('phone', at(9));
      await ipad.write('ipad', at(9, 1));
      backend.before = (r) async {
        if (r.method == 'PATCH' && r.table == 'scores') {
          backend.before = null;
          await phone.sync();
        }
      };

      await ipad.sync();
      await ipad.sync();

      expect(cloudNotes(backend), ['phone']);
      expect(await ipad.marked(), 'ipad');
      expect(await ipad.other(), 'phone');
      await settle([ipad, phone]);
    });

    test('an update that matches no row is reported', () async {
      final [ipad] = await synced(['ipad']);
      await ipad.write('n2', at(9));
      backend.refuseScoreUpdates = true;

      final result = await ipad.trySync();

      expect(result.isSuccess, isFalse);
      expect(result.errorMessage, contains('score'));
      expect((await ipad.scoreRows()).single.isDirty, isTrue);
      expect(cloudNotes(backend), ['n1']);
    });

    test('a refused first insert is reported', () async {
      final ipad = await device('ipad');
      await ipad.addSong();
      await ipad.write('n1', at(9));
      backend.error = (r) => r.method == 'POST' && r.table == 'scores'
          ? const BackendError(403, '42501', 'row-level security')
          : null;

      final result = await ipad.trySync();

      expect(result.isSuccess, isFalse);
      expect((await ipad.scoreRows()).single.isDirty, isTrue);
    });

    test(
      'a first insert for a version that vanished is not an error',
      () async {
        final ipad = await device('ipad');
        await ipad.addSong();
        await ipad.write('n1', at(9));
        backend.before = (r) {
          if (r.method == 'POST' && r.table == 'scores') {
            backend.rows('song_versions').clear();
          }
        };
        backend.fail = (r) =>
            r.table == 'song_versions' &&
            r.url.queryParameters['select'] == 'id, updated_at';

        final result = await ipad.trySync();

        expect(result.errorMessage, isNot(contains('score')));
        expect((await ipad.scoreRows()).single.isDirty, isTrue);
      },
    );

    test('an id taken by something else is replaced by a random one', () async {
      final ipad = await device('ipad');
      await ipad.addSong();
      await ipad.write('n1', at(9));
      backend.rows('scores').add({
        'id': firstNotesId(_song),
        'version_id': _song2,
        'deleted_at': null,
      });
      backend.rows('song_versions').add({
        'id': _song2,
        'owner_id': _ben,
        'updated_at': '2026-01-01T00:00:00Z',
      });

      await ipad.sync();

      expect(cloudNotes(backend), ['n1']);
      expect(backend.scoresOf(_song).single['id'], isNot(firstNotesId(_song)));
      expect((await ipad.scoreRows()).single.isDirty, isFalse);
    });

    test('a score marked deleted in the cloud is written again', () async {
      final [ipad] = await synced(['ipad']);
      await ipad.write('n2', at(9));
      backend.touch(backend.scoresOf(_song).single, {
        'deleted_at': '2026-06-01T10:00:00Z',
      });

      await ipad.sync();

      expectOneRow(backend, ['n2']);
      await settle([ipad]);
    });
  });

  group('a lost answer', () {
    for (final update in [false, true]) {
      final what = update ? 'update' : 'insert';

      Future<Device> lost() async {
        final Device ipad;
        if (update) {
          [ipad] = await synced(['ipad']);
          await ipad.write('sent', at(9));
        } else {
          ipad = await device('ipad');
          await ipad.addSong();
          await ipad.write('sent', at(9));
        }
        backend.loseAnswer = (r) => r.table == 'scores' && r.isWrite;
        expect((await ipad.trySync()).isOffline, isTrue);
        backend.loseAnswer = null;
        expect(cloudNotes(backend), ['sent']);
        return ipad;
      }

      test('of an $what makes no conflict', () async {
        final ipad = await lost();

        await ipad.sync();

        expect(await ipad.conflicts(), isEmpty);
        expect((await ipad.scoreRows()).single.isDirty, isFalse);
        await settle([ipad]);
        await expectEverywhere([ipad], 'sent');
      });

      test(
        'of an $what, then another edit: a conflict, nothing lost',
        () async {
          final ipad = await lost();
          await ipad.write('edited since', at(9, 30));

          await ipad.sync();

          expect(await ipad.marked(), 'edited since');
          expect(await ipad.other(), 'sent');
          await ipad.keepMine();
          await settle([ipad]);
          await expectEverywhere([ipad], 'edited since');
        },
      );
    }
  });

  group('two unsynced rows of one song', () {
    const older = 'aaaaaaaa-1111-4111-8111-111111111111';
    const newer = 'aaaaaaaa-2222-4222-8222-222222222222';

    Future<Device> twoRows({
      required String? v5,
      String first = 'older',
      String second = 'newer',
      bool third = false,
    }) async {
      final ipad = await device('ipad');
      await ipad.addSong();
      await ipad.sync();
      if (third) {
        final row = await _oldRow(ipad, 'third');
        backend.insertScore(_payload(row));
      }
      final v5Id = firstNotesId(_song);
      await (ipad.db.into(ipad.db.scores)).insert(
        await _oldRow(
          ipad,
          first,
          id: v5 == 'older' ? v5Id : older,
          time: at(9),
        ),
      );
      await (ipad.db.into(ipad.db.scores)).insert(
        await _oldRow(
          ipad,
          second,
          id: v5 == 'newer' ? v5Id : newer,
          time: at(9, 1),
        ),
      );
      return ipad;
    }

    Future<Set<String>> all(Device ipad) async => {
      ...cloudNotes(backend),
      for (final row in await ipad.scoreRows())
        ((((jsonDecode(row.sectionsJson) as List).first as Map)['measures']
                        as List)
                    .first
                as Map)['events'][0]['id']
            as String,
    };

    for (final v5 in ['older', 'newer', null]) {
      for (final mine in [true, false]) {
        test('the v5 id on ${v5 ?? 'neither'}: both survive, then '
            '${mine ? 'keep mine' : 'use the cloud'}', () async {
          final ipad = await twoRows(v5: v5);

          await ipad.sync();

          expect(await all(ipad), {'older', 'newer'});
          expect(await ipad.conflicts(), [_song]);
          expect(backend.scoresOf(_song), hasLength(1));
          final wanted = mine ? await ipad.marked() : await ipad.other();
          mine ? await ipad.keepMine() : await ipad.useCloud();
          await ipad.sync();
          await ipad.sync();
          await settle([ipad]);
          await expectEverywhere([ipad], wanted!);
        });
      }

      test('the v5 id on ${v5 ?? 'neither'}, with the same notes: one row, no '
          'conflict', () async {
        final ipad = await twoRows(v5: v5, first: 'same', second: 'same');

        await ipad.sync();

        await settle([ipad]);
        await expectEverywhere([ipad], 'same');
      });

      test('the v5 id on ${v5 ?? 'neither'}, with a third copy in the cloud: '
          'it asks twice', () async {
        final ipad = await twoRows(v5: v5, third: true);

        await ipad.sync();
        expect(await all(ipad), {'older', 'newer', 'third'});
        final first = await ipad.marked();
        await ipad.keepMine();
        await ipad.sync();
        await ipad.sync();

        // The other local copy is still here, and asked about.
        final left = first == 'newer' ? 'older' : 'newer';
        expect(await ipad.conflicts(), [_song]);
        expect(await all(ipad), containsAll([left, first]));
        expect(await ipad.marked(), left);
        expect(await ipad.other(), first);
        await ipad.useCloud();
        await settle([ipad]);
        await expectEverywhere([ipad], first!);
      });
    }
  });

  group('another unsynced row that holds the cloud id', () {
    /// The cloud has [cloud] under the first-notes id; so does a local row
    /// with other notes, beside a newer one.
    Future<Device> taken(String cloud) async {
      final ipad = await device('ipad');
      await ipad.addSong();
      await ipad.sync();
      backend.insertScore({
        ..._payload(await _oldRow(ipad, cloud)),
        'id': firstNotesId(_song),
      });
      await (ipad.db.into(ipad.db.scores)).insert(
        await _oldRow(ipad, 'older', id: firstNotesId(_song), time: at(9)),
      );
      await (ipad.db.into(ipad.db.scores))
          .insert(await _oldRow(ipad, 'newer', time: at(9, 1)));
      return ipad;
    }

    Future<Set<String>> marks(Device ipad) async => {
      for (final row in await ipad.scoreRows())
        Device.mark(_notesOf(ipad, row)),
    };

    test('is kept when the other one is what the cloud has', () async {
      final ipad = await taken('newer');

      await ipad.sync();

      expect(await marks(ipad), {'older', 'newer'});
    });

    for (final mine in [true, false]) {
      test('is kept when the user chooses to '
          '${mine ? 'keep mine' : 'use the cloud'}', () async {
        final ipad = await taken('third');
        await ipad.sync();
        expect(await ipad.marked(), 'newer');

        mine ? await ipad.keepMine() : await ipad.useCloud();

        expect(await marks(ipad), {'older', mine ? 'newer' : 'third'});
      });
    }
  });

  group('the first sync', () {
    test('that renames and then goes offline leaves one song with its '
        'notes', () async {
      final ipad = await device('ipad');
      // Made signed out, with an old id.
      ipad.session.signInAs(null);
      await ipad.addSong('song_1');
      await ipad.write('n1', at(9), 'song_1');
      ipad.session.signInAs(_me);
      backend.fail = (r) => r.isWrite && r.table != 'my_organizations';
      expect((await ipad.trySync()).isOffline, isTrue);
      final id = ipad.db.renamedSongIds['song_1']!;
      backend.fail = null;

      await ipad.sync();

      expect(await ipad.db.select(ipad.db.songs).get(), hasLength(1));
      expect(await ipad.marked(id), 'n1');
      expect(cloudNotes(backend, id), ['n1']);
      expect(backend.scoresOf(id).single['id'], firstNotesId(id));
      await settle([ipad]);
    });
  });

  group('a version deleted elsewhere', () {
    test('with unsynced notes here is back in the cloud', () async {
      final [ipad, phone] = await synced(['ipad', 'phone']);
      await ipad.write('unsent', at(9));
      await phone.delete(at(10));
      await phone.sync();

      await ipad.sync();
      await ipad.sync();
      await phone.sync();

      await settle([ipad, phone]);
      await expectEverywhere([ipad, phone], 'unsent');
    });

    test('while a pull runs: the song is kept and marked to be sent', () async {
      final [ipad] = await synced(['ipad']);
      // Saved and deleted elsewhere after this push: only the removal sees it.
      var done = false;
      backend.before = (r) async {
        if (!done && r.table == 'my_organizations') {
          done = true;
          await ipad.write('typed during the sync', at(9));
          backend.rows('song_versions').clear();
          backend.rows('scores').clear();
        }
      };

      await ipad.sync();

      final song = await ipad.db.select(ipad.db.songs).getSingle();
      expect(song.isDirty, isTrue);
      expect(await ipad.marked(), 'typed during the sync');
      await ipad.sync();
      expect(cloudNotes(backend), ['typed during the sync']);
      await settle([ipad]);
    });
  });

  group('notes that vanished from the cloud', () {
    test('are sent again when the version is still there', () async {
      final [ipad] = await synced(['ipad']);
      backend.rows('scores').clear();

      await ipad.sync();
      await ipad.sync();

      expectOneRow(backend, ['n1']);
      await settle([ipad]);
    });

    test('are not taken for gone by a deactivated account', () async {
      final [ipad] = await synced(['ipad']);
      final before = await ipad.scoreRows();
      // Deactivated while the sync runs: the scores come back hidden.
      backend.rows('profiles').add({'id': _me, 'deactivated_at': null});
      backend.before = (r) {
        if (r.url.queryParameters['select']?.contains('created_at') ?? false) {
          backend.rows('profiles').single['deactivated_at'] = 'now';
          backend.rows('scores').clear();
        }
      };

      final result = await ipad.trySync();

      expect(result.accountUnavailable, isTrue);
      expect(await ipad.scoreRows(), before);
    });
  });

  group('may be missing', () {
    test('until the sync has looked for the notes of a song', () async {
      final [_, phone] = await synced(['ipad', 'phone'], mark: null);

      expect((await phone.read()).mayBeMissing, isFalse);
      await (phone.db.delete(phone.db.cacheRecords)).go();
      expect((await phone.read()).mayBeMissing, isTrue);
      await phone.sync();
      expect((await phone.read()).mayBeMissing, isFalse);
    });
  });
}

/// The notes of a local row.
Score _notesOf(Device device, ScoreEntry row) => Score.fromJson({
  'id': row.id,
  'title': row.title,
  'timeSignature': jsonDecode(row.timeSignatureJson),
  'keySignature': row.keySignature,
  'tempo': row.tempo,
  'sections': jsonDecode(row.sectionsJson),
});

/// A local row written before first saves had a shared id: never sent.
Future<ScoreEntry> _oldRow(
  Device device,
  String mark, {
  String id = 'bbbbbbbb-0000-4000-8000-000000000001',
  DateTime? time,
}) async {
  final song = await device.song();
  final score = marking(song.toScore(), mark);
  return ScoreEntry(
    id: id,
    songId: _song,
    title: score.title,
    timeSignatureJson: jsonEncode(score.timeSignature.toJson()),
    keySignature: score.keySignature,
    tempo: score.tempo,
    sectionsJson: jsonEncode([for (final s in score.sections) s.toJson()]),
    metadataJson: jsonEncode({chordBasisKey: chordBasisOf(song)}),
    updatedAt: time ?? at(9),
    isDirty: true,
    editedAtMs: (time ?? at(9)).millisecondsSinceEpoch,
  );
}

/// [row] as another device would have sent it.
Map<String, dynamic> _payload(ScoreEntry row) => {
  'id': const Uuid().v4(),
  'version_id': row.songId,
  'title': row.title,
  'time_signature': jsonDecode(row.timeSignatureJson),
  'key_signature': row.keySignature,
  'tempo': row.tempo,
  'sections': jsonDecode(row.sectionsJson),
  'metadata': jsonDecode(row.metadataJson),
  'edited_at': '2026-06-01T07:00:00.000Z',
};
