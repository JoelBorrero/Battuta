import 'dart:convert';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/domain/entities/song_visibility.dart';
import 'package:battuta/features/score/data/repositories/drift_score_repository.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/sharing/data/song_sharing_repository_impl.dart';
import 'package:battuta/features/sharing/domain/entities/song_sharing.dart';
import 'package:battuta/features/sharing/domain/entities/song_suggestion.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

import '../../../support/fake_account_session.dart';
import '../../../support/fake_song_sharing.dart';

Map<String, dynamic> remoteRow(
  String id, {
  String owner = 'u-x',
  String label = 'Original',
  String? forkedFrom,
  String creator = 'u-x',
  String visibility = 'public',
}) => {
  'id': id,
  'song_id': 'work-1',
  'owner_id': owner,
  'label': label,
  'visibility': visibility,
  'forked_from_version_id': forkedFrom,
  'key': 'D',
  'tempo': 80,
  'time_signature_beats': 4,
  'time_signature_beat_value': 4,
  'sections_json': '[]',
  'tags_json': '[]',
  'created_at': '2026-11-01T10:00:00Z',
  'updated_at': '2026-11-01T10:00:00Z',
  'edited_at': '2026-11-01T10:00:00Z',
  'songs': {
    'id': 'work-1',
    'title': 'Amazing Grace',
    'artist': 'Newton',
    'created_by': creator,
  },
  'version_shares': <Object>[],
};

/// Notes that can't be written.
class _RefusingScores extends DriftScoreRepository {
  _RefusingScores(super.db, {super.session});

  @override
  Future<Either<Failure, Score>> saveScore(
    Score score, {
    String? songId,
  }) async => const Left(CacheFailure(message: 'disk full'));
}

void main() {
  late AppDatabase db;
  late FakeAccountSession session;
  late FakeSongSharingRemote remote;
  late DriftSongRepository songs;
  late DriftScoreRepository scores;
  late SongSharingRepositoryImpl repository;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    session = FakeAccountSession('u-me');
    remote = FakeSongSharingRemote();
    songs = DriftSongRepository(db, session: session);
    scores = DriftScoreRepository(db, session: session);
    repository = SongSharingRepositoryImpl(
      remote: remote,
      db: db,
      session: session,
      songs: songs,
      scores: scores,
    );
  });
  tearDown(() => db.close());

  Failure failureOf<T>(dynamic either) =>
      (either as dynamic).swap().getOrElse((_) => throw 'expected a failure')
          as Failure;

  Song localVersion({
    String id = 'v-src',
    String? owner,
    String? creator,
    String? forkedFrom,
  }) => Song(
    id: id,
    title: 'Amazing Grace',
    artist: 'Newton',
    key: 'G',
    tempo: 72,
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
    songWorkId: 'work-1',
    ownerId: owner,
    songCreatorId: creator,
    forkedFromVersionId: forkedFrom,
  );

  group('openVersion', () {
    test('caches another user\'s version read-only', () async {
      remote.rows['v-ext'] = remoteRow('v-ext');
      final song = (await repository.openVersion('v-ext'))
          .getOrElse((_) => throw 'x');

      expect(song.ownerId, 'u-x');
      expect(song.title, 'Amazing Grace');
      expect(song.songCreatorId, 'u-x');
      expect(song.visibility, SongVisibility.public);
      expect(song.isEditableBy('u-me'), isFalse);
      // It is in the local database, owned by somebody else, and clean.
      final stored = await (db.select(db.songs)).getSingle();
      expect(stored.accountId, 'u-me');
      expect(stored.isDirty, isFalse);
      expect(stored.remoteUpdatedAt, isNotNull);
      final save = await songs.saveSong(song.copyWith(key: 'A'));
      expect(failureOf(save).errorCode, BackendErrorCode.notOwner);
    });

    test('needs an account', () async {
      session.signInAs(null);
      final result = await repository.openVersion('v-ext');
      expect(failureOf(result).errorCode, BackendErrorCode.notSignedIn);
    });

    test('a missing version is a failure, not an exception', () async {
      final result = await repository.openVersion('nope');
      expect(failureOf(result).errorCode, BackendErrorCode.versionNotFound);
    });

    test('never overwrites a local edit of the same version', () async {
      remote.rows['v-mine'] = remoteRow(
        'v-mine',
        owner: 'u-me',
        creator: 'u-me',
      );
      await songs.saveSong(localVersion(id: 'v-mine').copyWith(key: 'E'));
      final song = (await repository.openVersion('v-mine'))
          .getOrElse((_) => throw 'x');
      expect(song.key, 'E');
    });
  });

  group('forkVersion', () {
    test('online it uses the backend and caches the copy as mine', () async {
      remote.forkRow = remoteRow(
        'v-new',
        owner: 'u-me',
        forkedFrom: 'v-ext',
        visibility: 'private',
      );
      final forked = (await repository.forkVersion(
        'v-ext',
        label: ' Mine ',
      )).getOrElse((_) => throw 'x');

      expect(remote.calls, ['fork:v-ext:Mine']);
      expect(forked.madeOffline, isFalse);
      expect(forked.song.id, 'v-new');
      expect(forked.song.label, 'Mine');
      expect(forked.song.ownerId, 'u-me');
      expect(forked.song.forkedFromVersionId, 'v-ext');
      expect(forked.song.isEditableBy('u-me'), isTrue);
      // The song belongs to somebody else: the title stays theirs.
      expect(forked.song.canEditTitleBy('u-me'), isFalse);
    });

    test(
      'offline it makes a local fork with the lineage and the score',
      () async {
        remote.failure = offlineFailure();
        final source = localVersion(owner: 'u-x', creator: 'u-x');
        // Cached copy of somebody else's version, as the sync leaves it.
        await db
            .into(db.songs)
            .insert(
              SongsCompanion.insert(
                id: source.id,
                title: source.title,
                artist: source.artist,
                key: source.key,
                tempo: source.tempo,
                createdAt: DateTime(2026),
                updatedAt: DateTime(2026),
                songWorkId: Value(source.songWorkId),
                ownerId: Value(source.ownerId),
                accountId: const Value('u-me'),
                songCreatorId: Value(source.songCreatorId),
              ),
            );
        // The cached copy is read-only, so seed its score directly.
        await db
            .into(db.scores)
            .insert(
              ScoresCompanion.insert(
                id: 'score-src',
                songId: const Value('v-src'),
                title: 'Chart',
                timeSignatureJson: '{"numerator":4,"denominator":4}',
                keySignature: 'G',
                tempo: 72,
                sectionsJson: '[]',
                updatedAt: DateTime(2026),
              ),
            );

        final forked = (await repository.forkVersion(
          'v-src',
          label: 'My take',
          cachedSource: source,
        )).getOrElse((_) => throw 'x');

        expect(forked.madeOffline, isTrue);
        expect(forked.song.id, isNot('v-src'));
        expect(forked.song.label, 'My take');
        expect(forked.song.forkedFromVersionId, 'v-src');
        expect(forked.song.songWorkId, 'work-1');
        expect(forked.song.ownerId, 'u-me');
        expect(forked.song.visibility, SongVisibility.private);
        expect(forked.song.songCreatorId, 'u-x');
        final row = await (db.select(
          db.songs,
        )..where((t) => t.id.equals(forked.song.id))).getSingle();
        // Pushed by the next sync.
        expect(row.isDirty, isTrue);
        // The score was copied under a new id.
        final copied = await (db.select(
          db.scores,
        )..where((t) => t.songId.equals(forked.song.id))).get();
        expect(copied, hasLength(1));
        expect(copied.single.id, isNot('score-src'));
      },
    );

    test(
      'a fork of my own version stays under my song (title editable)',
      () async {
        remote.failure = offlineFailure();
        final source = localVersion(owner: 'u-me');
        await songs.saveSong(source);
        final forked = (await repository.forkVersion(
          'v-src',
          label: 'Variant',
          cachedSource: source,
        )).getOrElse((_) => throw 'x');
        expect(forked.song.songCreatorId, 'u-me');
        expect(forked.song.canEditTitleBy('u-me'), isTrue);
      },
    );

    test('a blank name falls back to "<label> (copy)"', () async {
      remote.failure = offlineFailure();
      final source = localVersion(owner: 'u-me').copyWith(label: 'Live');
      await songs.saveSong(source);
      final forked = (await repository.forkVersion(
        'v-src',
        label: '  ',
        cachedSource: source,
      )).getOrElse((_) => throw 'x');
      expect(forked.song.label, 'Live (copy)');
    });

    test('offline without the version on the device is a failure', () async {
      remote.failure = offlineFailure();
      final result = await repository.forkVersion('v-ext', label: 'x');
      expect(failureOf(result).errorCode, BackendErrorCode.offline);
      expect(await db.select(db.songs).get(), isEmpty);
    });

    test('a version the backend does not know yet is forked locally', () async {
      // Mine, never synced: the backend answers version_not_found.
      final source = localVersion(owner: 'u-me');
      await songs.saveSong(source);
      final forked = (await repository.forkVersion(
        'v-src',
        label: 'Copy',
        cachedSource: source,
      )).getOrElse((_) => throw 'x');
      expect(forked.madeOffline, isTrue);
    });

    test('other backend errors do not fall back to a local copy', () async {
      remote.failure = BackendErrorCode.permissionDenied.failure(message: 'no');
      final result = await repository.forkVersion(
        'v-src',
        label: 'Copy',
        cachedSource: localVersion(owner: 'u-x'),
      );
      expect(failureOf(result).errorCode, BackendErrorCode.permissionDenied);
      expect(await db.select(db.songs).get(), isEmpty);
    });

    test('in local mode a fork is a local copy', () async {
      session.signInAs(null);
      final source = localVersion();
      await songs.saveSong(source);
      final forked = (await repository.forkVersion(
        'v-src',
        label: 'Copy',
        cachedSource: source,
      )).getOrElse((_) => throw 'x');
      expect(remote.calls, isEmpty);
      expect(forked.song.ownerId, isNull);
      expect(forked.song.forkedFromVersionId, 'v-src');
    });
  });

  group('offline copy', () {
    setUp(() => remote.failure = offlineFailure());

    Future<ForkedVersion> copy(Song source) async =>
        (await repository.forkVersion(
          source.id,
          label: 'Copy',
          cachedSource: source,
        )).getOrElse((f) => throw StateError(f.message));

    Future<Song> store([Song? song]) async =>
        (await songs.saveSong(song ?? localVersion(owner: 'u-me')))
            .getOrElse((f) => throw StateError(f.message));

    Future<void> seedScore({String sections = '[]'}) => db
        .into(db.scores)
        .insert(
          ScoresCompanion.insert(
            id: 'score-src',
            songId: const Value('v-src'),
            title: 'Chart',
            timeSignatureJson: '{"numerator":4,"denominator":4}',
            keySignature: 'G',
            tempo: 72,
            sectionsJson: sections,
            updatedAt: DateTime(2026),
          ),
        );

    test('with its notes, or with none, says nothing is missing', () async {
      final source = await store();
      expect((await copy(source)).notesMissing, isFalse);
      await seedScore();
      expect((await copy(source)).notesMissing, isFalse);
    });

    test('is made when the notes cannot be read, and says so', () async {
      final source = await store();
      await seedScore(sections: 'not json');
      final forked = await copy(source);
      expect(forked.notesMissing, isTrue);
      expect((await songs.getSongById(forked.song.id)).isRight(), isTrue);
    });

    test('is made when the notes cannot be written, and says so', () async {
      final source = await store();
      await seedScore();
      repository = SongSharingRepositoryImpl(
        remote: remote,
        db: db,
        session: session,
        songs: songs,
        scores: _RefusingScores(db, session: session),
      );
      final forked = await copy(source);
      expect(forked.notesMissing, isTrue);
      expect((await songs.getSongById(forked.song.id)).isRight(), isTrue);
    });

    test('says notes are missing when they were never downloaded', () async {
      final source = await store();
      await db
          .update(db.songs)
          .write(const SongsCompanion(remoteUpdatedAt: Value('2026-01-01T00:00:00Z')));
      expect((await copy(source)).notesMissing, isTrue);
    });

    for (final readable in [true, false]) {
      test('says notes are missing when they only wait as a cloud copy'
          '${readable ? '' : ' that cannot be read'}', () async {
        final source = await store();
        await db
            .into(db.cacheRecords)
            .insert(
              CacheRecordsCompanion.insert(
                accountId: 'u-me',
                recordKind: CacheKind.scoreConflict,
                recordId: 'v-src',
                json: readable
                    ? jsonEncode({
                        'id': 'cloud-row',
                        'version_id': 'v-src',
                        'title': 'Chart',
                        'time_signature': {'numerator': 4, 'denominator': 4},
                        'key_signature': 'G',
                        'tempo': 72,
                        'sections': <Object>[],
                        'updated_at': '2026-05-01T10:00:00Z',
                        'edited_at': '2026-05-01T10:00:00Z',
                      })
                    : '{}',
              ),
            );
        final notes = (await scores.getNotes('v-src'))
            .getOrElse((f) => throw StateError(f.message));
        expect(notes.cloud != null, readable);

        expect((await copy(source)).notesMissing, isTrue);
      });
    }

    test('has the stored chart, not the one the caller held', () async {
      final old = await store();
      await store(
        old.copyWith(
          key: 'A',
          sections: const [
            SongSection(
              id: 's',
              name: 'Verse',
              orderIndex: 0,
              chords: [ChordCell(root: 'F')],
            ),
          ],
        ),
      );
      final forked = await copy(old);
      expect(forked.song.key, 'A');
      expect(forked.song.sections.single.chords.single.root, 'F');
    });

    test('signed out, another account\'s song asks to sign in and nothing is '
        'written', () async {
      final source = await store();
      session.signInAs(null);
      final result = await repository.forkVersion(
        'v-src',
        label: 'Copy',
        cachedSource: source,
      );
      expect(failureOf(result).errorCode, BackendErrorCode.notSignedIn);
      expect(await db.select(db.songs).get(), hasLength(1));
    });

    test('signed in, a song that is gone is not copied', () async {
      final result = await repository.forkVersion(
        'v-src',
        label: 'Copy',
        cachedSource: localVersion(owner: 'u-me'),
      );
      expect(failureOf(result).errorCode, BackendErrorCode.versionNotFound);
      expect(await db.select(db.songs).get(), isEmpty);
    });

    test('a read that fails keeps its own answer, signed out too', () async {
      session.signInAs(null);
      final source = await store(localVersion());
      await db
          .update(db.songs)
          .write(const SongsCompanion(sectionsJson: Value('not json')));
      final result = await repository.forkVersion(
        'v-src',
        label: 'Copy',
        cachedSource: source,
      );
      expect(failureOf(result).errorCode, isNot(BackendErrorCode.notSignedIn));
    });
  });

  group('fork that was made but could not be read back', () {
    test('keeps the backend fork and never makes a local copy', () async {
      remote.forkRow = remoteRow('v-fork', owner: 'u-me');
      remote.forkReadFails = true;
      final forked = (await repository.forkVersion(
        'v-src',
        label: 'Mine',
        cachedSource: localVersion(owner: 'u-x'),
      )).getOrElse((_) => throw 'x');
      expect(forked.madeOffline, isFalse);
      expect(forked.song.id, 'v-fork');
      expect(forked.song.title, 'Amazing Grace');
      // Exactly one row: the fork the backend made, no local duplicate.
      expect((await db.select(db.songs).get()).map((r) => r.id), ['v-fork']);
    });
  });

  group('song search', () {
    test('passes the backend suggestions through and maps failures', () async {
      remote.suggestions = const [
        SongSuggestion(songWorkId: 'w1', title: 'Way Maker', versionCount: 2),
      ];
      final found = (await repository.searchSongs(
        'way',
      )).getOrElse((_) => throw 'x');
      expect(found.single.songWorkId, 'w1');
      remote.failure = offlineFailure();
      expect(
        failureOf(await repository.searchSongs('way')).errorCode,
        BackendErrorCode.offline,
      );
    });
  });
}
