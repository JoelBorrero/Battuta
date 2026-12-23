import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/chord_cell.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

void main() {
  late AppDatabase db;
  late DriftSongRepository repository;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repository = DriftSongRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Song createSampleSong({
    String id = 'song-1',
    String title = 'Way Maker',
    String artist = 'Sinach',
    String key = 'E',
    List<String> tags = const ['worship', 'miracles'],
  }) {
    final now = DateTime.now();
    return Song(
      id: id,
      title: title,
      artist: artist,
      key: key,
      tempo: 68,
      timeSignature: (4, 4),
      sections: [
        const SongSection(
          id: 'sec-1',
          name: 'Verse 1',
          chords: [
            ChordCell(root: 'E'),
            ChordCell(root: 'B'),
          ],
          lyrics: 'You are here, moving in our midst',
          orderIndex: 0,
        ),
      ],
      tags: tags,
      createdAt: now,
      updatedAt: now,
    );
  }

  group('saveSongIfUnchanged', () {
    Future<Song> store(Song song) async =>
        (await repository.saveSong(song))
            .getOrElse((f) => throw StateError(f.message));

    Future<SongEntry> row(String id) =>
        (db.select(db.songs)..where((t) => t.id.equals(id))).getSingle();

    BackendErrorCode? refusal(Either<Failure, Song> result) =>
        result.getLeft().toNullable()?.errorCode;

    test('refuses over newer content and leaves the row as it was', () async {
      final opened = await store(createSampleSong());
      await store(opened.copyWith(key: 'G'));
      final before = await row(opened.id);

      final result = await repository.saveSongIfUnchanged(
        opened.copyWith(tempo: 99),
        opened: opened,
      );

      expect(refusal(result), BackendErrorCode.songChanged);
      expect(await row(opened.id), before);
    });

    test('saves when what changed is what it would write', () async {
      final opened = await store(createSampleSong());
      await store(opened.copyWith(key: 'G'));

      final result = await repository.saveSongIfUnchanged(
        opened.copyWith(key: 'G', tempo: 99),
        opened: opened,
      );

      expect(result.isRight(), isTrue);
      expect((await row(opened.id)).tempo, 99);
    });

    test('keeps the stored names it was not asked to change', () async {
      final opened = await store(createSampleSong());
      await store(opened.copyWith(title: 'Renamed', artist: 'Other'));

      await repository.saveSongIfUnchanged(
        opened.copyWith(artist: 'Mine'),
        opened: opened.copyWith(artist: 'Other'),
      );

      final saved = await row(opened.id);
      expect(saved.title, 'Renamed');
      expect(saved.artist, 'Mine');
    });

    test('follows the id the first sync gave the song', () async {
      final opened = await store(createSampleSong());
      await (db.update(db.songs)..where((t) => t.id.equals(opened.id))).write(
        const SongsCompanion(id: Value('server-id'), key: Value('G')),
      );
      db.renamedSongIds[opened.id] = 'server-id';

      final refused = await repository.saveSongIfUnchanged(
        opened.copyWith(tempo: 99),
        opened: opened,
      );
      expect(refusal(refused), BackendErrorCode.songChanged);

      final saved = await repository.saveSongIfUnchanged(
        opened.copyWith(key: 'G', tempo: 99),
        opened: opened,
      );
      expect(
        saved.getOrElse((f) => throw StateError(f.message)).id,
        'server-id',
      );
      expect(await db.select(db.songs).get(), hasLength(1));
    });

    test('saves a deleted song again', () async {
      final opened = await store(createSampleSong());
      await (db.update(db.songs)..where((t) => t.id.equals(opened.id))).write(
        SongsCompanion(deletedAt: Value(DateTime.now()), key: const Value('G')),
      );

      final result = await repository.saveSongIfUnchanged(
        opened,
        opened: opened,
      );

      expect(result.isRight(), isTrue);
      expect((await row(opened.id)).deletedAt, isNull);
    });

    test('a song that is not mine is refused as not mine', () async {
      final opened = await store(createSampleSong());
      await (db.update(db.songs)..where((t) => t.id.equals(opened.id))).write(
        const SongsCompanion(ownerId: Value('u-x'), key: Value('G')),
      );

      final result = await repository.saveSongIfUnchanged(
        opened.copyWith(tempo: 99),
        opened: opened,
      );

      expect(refusal(result), BackendErrorCode.notOwner);
    });
  });

  group('DriftSongRepository (Offline Airplane Mode)', () {
    test('starts with empty song table', () async {
      final result = await repository.getAllSongs();
      expect(result.isRight(), isTrue);
      expect(result.getOrElse((_) => []), isEmpty);
    });

    test('saves and retrieves song preserving all fields', () async {
      final song = createSampleSong();
      final saveResult = await repository.saveSong(song);
      expect(saveResult.isRight(), isTrue);

      final getResult = await repository.getSongById('song-1');
      expect(getResult.isRight(), isTrue);

      final retrieved = getResult.getOrElse((_) => throw 'Failed');
      expect(retrieved.id, equals(song.id));
      expect(retrieved.title, equals(song.title));
      expect(retrieved.artist, equals(song.artist));
      expect(retrieved.key, equals(song.key));
      expect(retrieved.sections.length, equals(1));
      expect(
        retrieved.sections.first.lyrics,
        equals('You are here, moving in our midst'),
      );
      expect(retrieved.tags, equals(['worship', 'miracles']));
    });

    test('updates existing song on conflict', () async {
      final song = createSampleSong();
      await repository.saveSong(song);

      final updated = song.copyWith(
        title: 'Way Maker (Live)',
        tempo: 72,
        tags: ['worship', 'live'],
      );
      await repository.saveSong(updated);

      final getResult = await repository.getSongById('song-1');
      final retrieved = getResult.getOrElse((_) => throw 'Failed');
      expect(retrieved.title, equals('Way Maker (Live)'));
      expect(retrieved.tempo, equals(72));
      expect(retrieved.tags, equals(['worship', 'live']));
    });

    test('deletes song by id', () async {
      final song = createSampleSong();
      await repository.saveSong(song);

      final deleteResult = await repository.deleteSong('song-1');
      expect(deleteResult.isRight(), isTrue);

      final getResult = await repository.getSongById('song-1');
      expect(getResult.isLeft(), isTrue);
    });

    test('searches songs by title, artist, and tags', () async {
      await repository.saveSong(
        createSampleSong(
          id: 's1',
          title: 'Way Maker',
          artist: 'Sinach',
          tags: ['african', 'gospel'],
        ),
      );
      await repository.saveSong(
        createSampleSong(
          id: 's2',
          title: 'Goodness of God',
          artist: 'Bethel Music',
          tags: ['faith', 'worship'],
        ),
      );

      final titleSearch = await repository.searchSongs('maker');
      expect(titleSearch.getOrElse((_) => []).length, equals(1));
      expect(titleSearch.getOrElse((_) => []).first.id, equals('s1'));

      final artistSearch = await repository.searchSongs('bethel');
      expect(artistSearch.getOrElse((_) => []).length, equals(1));
      expect(artistSearch.getOrElse((_) => []).first.id, equals('s2'));

      final tagSearch = await repository.searchSongs('gospel');
      expect(tagSearch.getOrElse((_) => []).length, equals(1));
      expect(tagSearch.getOrElse((_) => []).first.id, equals('s1'));
    });

    test('watchAllSongs emits reactive updates on changes', () async {
      final stream = repository.watchAllSongs();
      final emissions = <List<Song>>[];
      final subscription = stream.listen(emissions.add);

      await pumpEventQueue();
      expect(emissions.last, isEmpty);

      final song = createSampleSong();
      await repository.saveSong(song);

      await pumpEventQueue();
      expect(emissions.last.length, equals(1));
      expect(emissions.last.first.title, equals(song.title));

      await subscription.cancel();
    });
  });
}
