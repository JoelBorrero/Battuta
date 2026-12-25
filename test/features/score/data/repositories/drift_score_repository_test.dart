import 'dart:convert';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/repertoire/domain/entities/song_score_mapper.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/score/data/repositories/drift_score_repository.dart';
import 'package:battuta/features/score/domain/entities/chord_symbol.dart';
import 'package:battuta/features/score/domain/entities/measure.dart';
import 'package:battuta/features/score/domain/entities/note_event.dart';
import 'package:battuta/features/score/domain/entities/pitch.dart';
import 'package:battuta/features/score/domain/entities/rhythmic_value.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/score/domain/entities/section.dart';
import 'package:battuta/features/score/domain/entities/time_signature.dart';
import 'package:battuta/features/score/domain/repositories/score_repository.dart';
import 'package:battuta/features/sync/data/local_data_claim.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart' hide State;
import 'package:uuid/uuid.dart';

import '../../../../support/fake_account_session.dart';

void main() {
  late AppDatabase db;
  late DriftScoreRepository repository;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repository = DriftScoreRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  notesTests(() => db);

  group(
    'DriftScoreRepository (Checklist: Lossless Score Tree Persistence)',
    () {
      test('Saving and reloading a Score preserves all Section, Measure, NoteEvent, and ChordSymbol properties without data loss', () async {
        // 1. Build detailed NoteEvents including pitches, rests, lyrics, ties, velocity
        final note1 = NoteEvent.note(
          id: 'n1',
          pitch: Pitch.parse('C#4'),
          rhythmicValue: RhythmicValue.quarter,
          tickOffset: 0,
          isTied: true,
          lyric: 'Gra-',
          velocity: 95,
        );

        const rest = NoteEvent.rest(
          id: 'r1',
          rhythmicValue: RhythmicValue.eighth,
          tickOffset: 480,
        );

        final note2 = NoteEvent.note(
          id: 'n2',
          pitch: Pitch.parse('Bb4'),
          rhythmicValue: RhythmicValue.eighth,
          tickOffset: 720,
          lyric: 'cious',
          velocity: 85,
        );

        final note3 = NoteEvent.note(
          id: 'n3',
          pitch: Pitch.parse('F5'),
          rhythmicValue: RhythmicValue.half,
          tickOffset: 960,
          lyric: 'Lord',
        );

        // 2. Build ChordSymbols with roots, qualities, bass notes, tick offsets
        final chord1 = ChordSymbol.parse('C#m7', tickOffset: 0);
        final chord2 = ChordSymbol.parse('F#/A#', tickOffset: 960);

        // 3. Build Measures
        final measure1 = Measure(
          number: 1,
          timeSignature: TimeSignature.fourFour,
          events: [note1, rest, note2, note3],
          chords: [chord1, chord2],
        );

        final measure2 = Measure(
          number: 2,
          timeSignature: TimeSignature.fourFour,
          events: [
            NoteEvent.note(
              id: 'n4',
              pitch: Pitch.parse('G#4'),
              rhythmicValue: RhythmicValue.whole,
              tickOffset: 0,
              lyric: 'Amen',
            ),
          ],
          chords: [ChordSymbol.parse('G#sus4')],
        );

        // 4. Build Sections with externalSyncId for v1.1 sync
        final sectionVerse = Section(
          id: 'sec-verse-1',
          name: 'Verse 1',
          externalSyncId: 'propresenter-uuid-verse-1234',
          measures: [measure1],
          repeatCount: 1,
          orderIndex: 0,
        );

        final sectionChorus = Section(
          id: 'sec-chorus',
          name: 'Chorus',
          externalSyncId: 'propresenter-uuid-chorus-5678',
          measures: [measure2],
          repeatCount: 2,
          orderIndex: 1,
        );

        // 5. Build Score
        final originalScore = Score(
          id: 'score-777',
          title: 'Amazing Grace (My Chains Are Gone)',
          composer: 'Chris Tomlin & Louie Giglio',
          artist: 'Chris Tomlin',
          timeSignature: TimeSignature.fourFour,
          keySignature: 'E',
          tempo: 65,
          sections: [sectionVerse, sectionChorus],
          metadata: const {
            'ccli': 4768151,
            'copyright': '2006 worshiptogether.com songs',
          },
        );

        // 6. Save Score to offline database
        final saveResult = await repository.saveScore(
          originalScore,
          songId: 'song-grace-1',
        );
        expect(saveResult.isRight(), isTrue);

        // 7. Reload Score from offline database
        final getResult = await repository.getScoreById('score-777');
        expect(getResult.isRight(), isTrue);

        final reloadedScore = getResult.getOrElse((_) => throw 'Failed');

        // 8. Verify exact equality of Score tree
        expect(reloadedScore, equals(originalScore));

        // 9. Deep verification of Section properties & externalSyncId
        expect(reloadedScore.sections.length, equals(2));
        final reloadedVerse = reloadedScore.sections[0];
        expect(reloadedVerse.id, equals('sec-verse-1'));
        expect(reloadedVerse.name, equals('Verse 1'));
        expect(
          reloadedVerse.externalSyncId,
          equals('propresenter-uuid-verse-1234'),
        );
        expect(reloadedVerse.repeatCount, equals(1));
        expect(reloadedVerse.orderIndex, equals(0));

        final reloadedChorus = reloadedScore.sections[1];
        expect(
          reloadedChorus.externalSyncId,
          equals('propresenter-uuid-chorus-5678'),
        );
        expect(reloadedChorus.repeatCount, equals(2));

        // 10. Deep verification of Measure properties
        expect(reloadedVerse.measures.length, equals(1));
        final m1 = reloadedVerse.measures[0];
        expect(m1.number, equals(1));
        expect(m1.timeSignature, equals(TimeSignature.fourFour));
        expect(m1.totalTicks, equals(1920));
        expect(m1.isComplete, isTrue);

        // 11. Deep verification of NoteEvents (pitches, rests, ties, lyrics, velocities)
        expect(m1.events.length, equals(4));

        // Event 0: C#4 tied note
        expect(m1.events[0].id, equals('n1'));
        expect(m1.events[0].isNote, isTrue);
        expect(m1.events[0].pitch?.scientificNotation, equals('C#4'));
        expect(m1.events[0].rhythmicValue, equals(RhythmicValue.quarter));
        expect(m1.events[0].tickOffset, equals(0));
        expect(m1.events[0].isTied, isTrue);
        expect(m1.events[0].lyric, equals('Gra-'));
        expect(m1.events[0].velocity, equals(95));

        // Event 1: Rest
        expect(m1.events[1].id, equals('r1'));
        expect(m1.events[1].isRest, isTrue);
        expect(m1.events[1].pitch, isNull);
        expect(m1.events[1].rhythmicValue, equals(RhythmicValue.eighth));
        expect(m1.events[1].tickOffset, equals(480));

        // Event 2: Bb4 note
        expect(m1.events[2].pitch?.scientificNotation, equals('Bb4'));
        expect(m1.events[2].rhythmicValue, equals(RhythmicValue.eighth));
        expect(m1.events[2].tickOffset, equals(720));
        expect(m1.events[2].lyric, equals('cious'));

        // Event 3: F5 note
        expect(m1.events[3].pitch?.scientificNotation, equals('F5'));
        expect(m1.events[3].rhythmicValue, equals(RhythmicValue.half));
        expect(m1.events[3].tickOffset, equals(960));
        expect(m1.events[3].lyric, equals('Lord'));

        // 12. Deep verification of ChordSymbols (roots, qualities, bass notes, offsets)
        expect(m1.chords.length, equals(2));
        expect(m1.chords[0].root, equals('C#'));
        expect(m1.chords[0].quality, equals('m7'));
        expect(m1.chords[0].bass, isNull);
        expect(m1.chords[0].tickOffset, equals(0));

        expect(m1.chords[1].root, equals('F#'));
        expect(m1.chords[1].bass, equals('A#'));
        expect(m1.chords[1].tickOffset, equals(960));
        expect(m1.chords[1].text, equals('F#/A#'));

        // 13. Query by SongId
        final songScoreResult = await repository.getScoreBySongId(
          'song-grace-1',
        );
        expect(songScoreResult.isRight(), isTrue);
        expect(songScoreResult.getOrElse((_) => null), equals(originalScore));
      });

      test('deleteScore removes score from database', () async {
        const score = Score(
          id: 's-to-delete',
          title: 'Temporary Score',
          sections: [],
        );

        await repository.saveScore(score);
        final deleteResult = await repository.deleteScore('s-to-delete');
        expect(deleteResult.isRight(), isTrue);

        final getResult = await repository.getScoreById('s-to-delete');
        expect(getResult.isLeft(), isTrue);
      });

      test('watchScore streams score updates', () async {
        final stream = repository.watchScore('watched-score');
        final emissions = <Score?>[];
        final sub = stream.listen(emissions.add);

        await pumpEventQueue();
        expect(emissions.last, isNull);

        const score = Score(
          id: 'watched-score',
          title: 'Watched Song',
          sections: [],
        );
        await repository.saveScore(score);

        await pumpEventQueue();
        expect(emissions.last?.title, equals('Watched Song'));

        await sub.cancel();
      });
    },
  );
}

const _songId = '3f2b8c4e-1a2b-4c3d-8e9f-0a1b2c3d4e5f';

/// Saving and reading the notes of a song.
void notesTests(AppDatabase Function() database) {
  group('notes of a song', () {
    late AppDatabase db;
    late FakeAccountSession session;
    late DriftSongRepository songs;
    late DriftScoreRepository notes;

    setUp(() {
      db = database();
      session = FakeAccountSession()..signInAs('u1');
      songs = DriftSongRepository(db, session: session);
      notes = DriftScoreRepository(db, session: session);
    });

    Song song({String id = _songId, String root = 'C'}) => Song(
      id: id,
      title: 'Song',
      artist: 'Artist',
      key: 'C',
      tempo: 100,
      notes: 'private rehearsal notes',
      sections: [
        SongSection(
          id: 'verse',
          name: 'Verse',
          chords: [ChordCell(root: root)],
          orderIndex: 0,
        ),
      ],
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

    Future<Song> addSong({String id = _songId}) async =>
        (await songs.saveSong(song(id: id))).getOrElse((f) => fail(f.message));

    Future<Either<Failure, StoredNotes>> save(
      Song of, {
      NotesRevision? expected,
      Map<String, Object?>? currentBasis,
      Map<String, Object?>? writtenFor,
      int tempo = 100,
    }) => notes.saveNotes(
      of.id,
      of.toScore().copyWith(tempo: tempo),
      expected: expected,
      currentBasis: currentBasis ?? chordBasisOf(of),
      writtenFor: writtenFor ?? chordBasisOf(of),
    );

    Future<StoredNotes?> read(String id) async =>
        (await notes.getNotes(id)).getOrElse((f) => fail(f.message)).stored;

    BackendErrorCode? code(Either<Failure, Object?> result) =>
        result.getLeft().toNullable()?.errorCode;

    Future<List<ScoreEntry>> rows() => db.select(db.scores).get();

    Future<void> insertRow(
      String id, {
      required bool dirty,
      int edited = 0,
      String songId = _songId,
    }) => db
        .into(db.scores)
        .insert(
          ScoresCompanion.insert(
            id: id,
            songId: Value(songId),
            title: id,
            timeSignatureJson: '{"numerator":4,"denominator":4}',
            keySignature: 'C',
            tempo: 100,
            sectionsJson: '[]',
            updatedAt: DateTime(2026),
            isDirty: Value(dirty),
            editedAtMs: Value(edited),
          ),
        );

    test('a first save uses an id made from the song id', () async {
      final a = await addSong();
      final saved = (await save(a)).getOrElse((f) => fail(f.message));

      expect(saved.score.id, const Uuid().v5(Namespace.url.value, _songId));
      expect(saved.score.metadata, {chordBasisKey: chordBasisOf(a)});
      expect(fittedScore(a, saved.score), isNotNull);
      expect((await read(a.id))!.revision, saved.revision);
      final row = (await rows()).single;
      expect(row.isDirty, isTrue);
      expect(row.songId, _songId);
      expect(row.metadataJson, isNot(contains('private')));
    });

    test('a song whose id is not a UUID yet', () async {
      final a = await addSong(id: 'song_1');
      final saved = (await save(a)).getOrElse((f) => fail(f.message));
      expect(saved.score.id, 'score-song_1');
    });

    test('a later save keeps the row and what the sync knows of it', () async {
      final a = await addSong();
      await insertRow('online-id', dirty: false);
      await db
          .update(db.scores)
          .write(const ScoresCompanion(remoteUpdatedAt: Value('stamp')));
      final first = (await read(a.id))!;

      final saved = (await save(
        a,
        expected: first.revision,
        tempo: 120,
      )).getOrElse((f) => fail(f.message));

      expect(saved.score.id, 'online-id');
      expect(saved.revision, isNot(first.revision));
      expect((await rows()).single.remoteUpdatedAt, 'stamp');
    });

    test('notes written for other chords keep that basis', () async {
      final a = await addSong();
      final other = chordBasisOf(song(root: 'D'));
      final saved = (await save(
        a,
        writtenFor: other,
      )).getOrElse((f) => fail(f.message));
      expect(saved.score.metadata, {chordBasisKey: other});
      expect(fittedScore(a, saved.score), isNull);
    });

    test('a missing, deleted or foreign song: nothing is written', () async {
      expect(code(await save(song())), BackendErrorCode.versionNotFound);

      final a = await addSong();
      await db
          .update(db.songs)
          .write(const SongsCompanion(remoteUpdatedAt: Value('stamp')));
      await songs.deleteSong(a.id);
      expect(code(await save(a)), BackendErrorCode.versionNotFound);

      await db
          .update(db.songs)
          .write(const SongsCompanion(deletedAt: Value(null)));
      session.signInAs('u2');
      expect(code(await save(a)), BackendErrorCode.notOwner);

      expect(await rows(), isEmpty);
    });

    test('notes changed since they were read: nothing is written', () async {
      final a = await addSong();
      final first = (await save(a)).getOrElse((f) => fail(f.message));
      await save(a, expected: first.revision, tempo: 110);
      final before = await rows();

      expect(
        code(await save(a, expected: first.revision, tempo: 130)),
        BackendErrorCode.notesChanged,
      );
      // "I saw none", but there are notes now.
      expect(code(await save(a, tempo: 130)), BackendErrorCode.notesChanged);
      expect(await rows(), before);
    });

    test('of two saves that saw the same notes, one is refused', () async {
      final a = await addSong();
      final results = await Future.wait([
        save(a, tempo: 110),
        save(a, tempo: 130),
      ]);
      expect(results.map(code), [null, BackendErrorCode.notesChanged]);
      expect((await rows()).single.tempo, 110);
    });

    test('other notes with the same edit time are not those read', () async {
      final a = await addSong();
      final first = (await save(a)).getOrElse((f) => fail(f.message));
      await db
          .update(db.scores)
          .write(const ScoresCompanion(sectionsJson: Value('[]')));
      expect(
        code(await save(a, expected: first.revision)),
        BackendErrorCode.notesChanged,
      );
    });

    test('of two unsynced rows the one edited last is read', () async {
      await addSong();
      await insertRow('a-old', dirty: true, edited: 1);
      await insertRow('z-new', dirty: true, edited: 2);
      expect((await read(_songId))!.score.id, 'z-new');
    });

    test('chords changed since they were read: nothing is written', () async {
      final a = await addSong();
      await songs.saveSong(song(root: 'D'));
      expect(code(await save(a)), BackendErrorCode.chordsChanged);
      expect(await rows(), isEmpty);
    });

    test('of two rows the unsynced, then latest, one is read', () async {
      await addSong();
      await insertRow('b-clean-newest', dirty: false, edited: 9);
      await insertRow('d-dirty-old', dirty: true, edited: 1);
      await insertRow('c-dirty-new', dirty: true, edited: 2);
      await insertRow('a-dirty-new', dirty: true, edited: 2);

      expect((await read(_songId))!.score.id, 'a-dirty-new');
      expect(
        (await notes.watchNotes(_songId).first).stored!.score.id,
        'a-dirty-new',
      );
      final bySong = await notes.getScoreBySongId(_songId);
      expect(bySong.getOrElse((f) => fail(f.message))!.id, 'a-dirty-new');
    });

    test('unsynced notes of a song of another account are not read', () async {
      await addSong();
      await insertRow('theirs-dirty', dirty: true, edited: 9);
      session.signInAs('u2');
      // Also with the row of their song only as a cached version of u2.
      await db
          .update(db.songs)
          .write(const SongsCompanion(accountId: Value('u2')));

      expect(await read(_songId), isNull);
      expect((await notes.watchNotes(_songId).first).stored, isNull);
      expect(
        (await notes.getScoreBySongId(_songId)).getOrElse((f) => fail('$f')),
        isNull,
      );

      await insertRow('synced', dirty: false);
      expect((await read(_songId))!.score.id, 'synced');
    });

    test('a first save never takes the row of another song', () async {
      final a = await addSong();
      final taken = firstNotesId(a.id);
      await insertRow(taken, dirty: true, songId: 'other');

      final saved = (await save(a)).getOrElse((f) => fail(f.message));

      expect(saved.score.id, isNot(taken));
      expect((await rows()).map((r) => r.songId).toSet(), {'other', _songId});
    });

    test('watchNotes follows a save', () async {
      final a = await addSong();
      final seen = expectLater(
        notes.watchNotes(a.id).map((n) => n.stored?.score.tempo),
        emitsThrough(111),
      );
      await save(a, tempo: 111);
      await seen;
    });

    Future<UnreadableNotes?> unreadable(String id) async =>
        (await notes.unreadableNotes(id)).getOrElse((f) => fail(f.message));

    Future<void> breakRow() => db
        .update(db.scores)
        .write(const ScoresCompanion(sectionsJson: Value('broken')));

    Future<void> cloudWaits(Object sections) => db
        .into(db.cacheRecords)
        .insert(
          CacheRecordsCompanion.insert(
            accountId: 'u1',
            recordKind: CacheKind.scoreConflict,
            recordId: _songId,
            json: jsonEncode({
              'id': 'cloud-row',
              'version_id': _songId,
              'title': 'Song',
              'time_signature': {'numerator': 4, 'denominator': 4},
              'key_signature': 'C',
              'tempo': 100,
              'sections': sections,
              'metadata': <String, Object?>{},
              'edited_at': '2026-06-01T10:00:00Z',
              'updated_at': '2026-06-01T10:00:00.000001Z',
            }),
          ),
        );

    test('notes that can be read, or none, are not unreadable', () async {
      final a = await addSong();
      expect(await unreadable(a.id), isNull);
      await save(a);
      expect(await unreadable(a.id), isNull);
    });

    test('a row that cannot be decoded can be replaced by its revision, '
        'and only by it', () async {
      final a = await addSong();
      await save(a);
      await breakRow();
      final row = (await rows()).single;

      expect((await notes.getNotes(a.id)).isLeft(), isTrue);
      final broken = (await unreadable(a.id))!;
      expect(broken.revision, (
        editedAtMs: row.editedAtMs,
        sectionsJson: 'broken',
      ));
      expect(broken.cloudWaits, isFalse);
      expect(broken.cloud, isNull);

      expect(code(await save(a)), BackendErrorCode.notesChanged);
      expect((await rows()).single, row);

      final saved = await save(a, expected: broken.revision, tempo: 111);
      expect(saved.getOrElse((f) => fail(f.message)).score.tempo, 111);
      expect((await rows()).single.id, row.id);
    });

    test('unreadable notes say whether a cloud copy waits, and give it only '
        'when it can be read', () async {
      final a = await addSong();
      await save(a);
      await breakRow();
      await cloudWaits(<Object>[]);
      var broken = (await unreadable(a.id))!;
      expect(broken.cloudWaits, isTrue);
      expect(broken.cloud?.revision.id, 'cloud-row');

      await db.delete(db.cacheRecords).go();
      await cloudWaits(['broken']);
      broken = (await unreadable(a.id))!;
      expect(broken.cloudWaits, isTrue);
      expect(broken.cloud, isNull);
    });

    test('a renamed song is reached through its old id', () async {
      final old = await addSong(id: 'song_1');
      await migrateLegacySongIds(db, 'u1');
      final newId = db.renamedSongIds['song_1']!;

      final saved = (await save(old)).getOrElse((f) => fail(f.message));

      expect((await rows()).single.songId, newId);
      expect(saved.score.id, firstNotesId(newId));
      expect((await read('song_1'))!.revision, saved.revision);
      expect(
        (await notes.watchNotes('song_1').first).stored!.score.id,
        saved.score.id,
      );
      final bySong = await notes.getScoreBySongId('song_1');
      expect(bySong.getOrElse((f) => fail(f.message))!.id, saved.score.id);
    });
  });
}
