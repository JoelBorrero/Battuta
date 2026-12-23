import 'dart:async';

import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/repertoire/data/repositories/in_memory_song_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

class _RefusingSongs extends InMemorySongRepository {
  _RefusingSongs({super.initialSongs});

  @override
  Future<Either<Failure, Song>> saveSong(Song song) async =>
      Left(BackendErrorCode.notOwner.failure());

  @override
  Future<Either<Failure, void>> deleteSong(String id) async =>
      Left(BackendErrorCode.notOwner.failure());
}

/// Writes that finish when the test says so.
class _ManualSongs extends InMemorySongRepository {
  _ManualSongs({super.initialSongs});

  final saves = <Completer<bool>>[];
  final deletes = <Completer<bool>>[];

  @override
  Future<Either<Failure, Song>> saveSong(Song song) async {
    final ok = Completer<bool>();
    saves.add(ok);
    return await ok.future
        ? super.saveSong(song)
        : Left(BackendErrorCode.notOwner.failure());
  }

  @override
  Future<Either<Failure, void>> deleteSong(String id) async {
    final ok = Completer<bool>();
    deletes.add(ok);
    return await ok.future
        ? super.deleteSong(id)
        : Left(BackendErrorCode.notOwner.failure());
  }
}

Future<ProviderContainer> _loaded(InMemorySongRepository repository) async {
  final container = ProviderContainer(
    overrides: [songRepositoryProvider.overrideWithValue(repository)],
  );
  addTearDown(container.dispose);
  container.listen(repertoireProvider, (_, _) {});
  await container.read(repertoireProvider.future);
  return container;
}

List<String> _keys(ProviderContainer container) => [
  for (final s in container.read(repertoireProvider).value!) '${s.id}:${s.key}',
];

Song song(String id, {String key = 'G'}) => Song(
  id: id,
  title: 'Song $id',
  artist: 'A',
  key: key,
  tempo: 80,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

/// Also a read that finishes when the test says so. It answers with what was
/// stored when it started.
class _ManualReads extends _ManualSongs {
  _ManualReads({super.initialSongs});

  /// Set to make the next read wait.
  Completer<void>? holdNext;

  @override
  Future<Either<Failure, List<Song>>> getAllSongs() async {
    final hold = holdNext;
    holdNext = null;
    final result = await super.getAllSongs();
    await hold?.future;
    return result;
  }
}

/// Lists a song that is not there any more.
class _GoneSongs extends InMemorySongRepository {
  _GoneSongs(this.real) : super(initialSongs: const []);
  final InMemorySongRepository real;

  @override
  Future<Either<Failure, List<Song>>> getAllSongs() async => Right([song('a')]);

  @override
  Future<Either<Failure, Song>> getSongById(String id) => real.getSongById(id);

  /// The database refuses it, without a code; the fake would accept it.
  @override
  Future<Either<Failure, void>> deleteSong(String id) async =>
      const Left(CacheFailure(message: 'not found'));
}

/// Stores the song [from] under the id [to], as after the first sync.
class _RenamingSongs extends InMemorySongRepository {
  _RenamingSongs({required this.from, required this.to, super.initialSongs});

  final String from;
  final String to;
  bool renamed = false;
  bool refuse = false;

  Future<void> rename() async {
    final old = (await super.getSongById(from)).getOrElse((f) => throw f);
    await super.deleteSong(from);
    await super.saveSong(old.copyWith(id: to));
    renamed = true;
  }

  String _current(String id) => renamed && id == from ? to : id;

  @override
  Future<Either<Failure, Song>> getSongById(String id) =>
      super.getSongById(_current(id));

  @override
  Future<Either<Failure, Song>> saveSong(Song song) async => refuse
      ? Left(BackendErrorCode.notOwner.failure())
      : super.saveSong(song.copyWith(id: _current(song.id)));

  /// Set to make the next delete wait, then be refused.
  Completer<void>? holdDelete;

  @override
  Future<Either<Failure, void>> deleteSong(String id) async {
    if (holdDelete case final hold?) {
      await hold.future;
      return Left(BackendErrorCode.notOwner.failure());
    }
    return refuse
        ? Left(BackendErrorCode.notOwner.failure())
        : super.deleteSong(_current(id));
  }
}

/// A screen still holds the old id of a renamed song. Its writes are made with
/// the list not reloaded yet (`listed` old) and reloaded (`listed` new).
void renamedSongTests() {
  for (final reloaded in [false, true]) {
    group('a renamed song, list ${reloaded ? 'reloaded' : 'not reloaded'}', () {
      late _RenamingSongs songs;
      late ProviderContainer container;

      setUp(() async {
        songs = _RenamingSongs(
          from: 'old',
          to: 'new',
          initialSongs: [song('old')],
        );
        container = await _loaded(songs);
        await songs.rename();
        if (reloaded) {
          container.invalidate(repertoireProvider);
          await container.read(repertoireProvider.future);
        }
      });

      Future<List<String>> listed() async {
        await container.read(repertoireProvider.future);
        return _keys(container);
      }

      Repertoire notifier() => container.read(repertoireProvider.notifier);

      test('a save lists it under its new id', () async {
        expect(await notifier().updateSong(song('old', key: 'A')), isNull);
        expect(await listed(), ['new:A']);
      });

      test('an import lists it once', () async {
        await notifier().importSongs([song('old', key: 'A')]);
        expect(await listed(), ['new:A']);
      });

      test('a delete takes it off the list', () async {
        expect(await notifier().deleteSong('old'), isNull);
        expect(await listed(), isEmpty);
      });

      test('a refused save lists what is stored', () async {
        songs.refuse = true;
        expect(await notifier().updateSong(song('old', key: 'A')), isNotNull);
        expect(await listed(), ['new:G']);
      });

      test('a refused delete lists what is stored', () async {
        songs.refuse = true;
        expect(await notifier().deleteSong('old'), isNotNull);
        expect(await listed(), ['new:G']);
      });
    });
  }
}

void main() {
  test(
    'a delete refused after the list was reloaded lists the song once',
    () async {
      final songs = _RenamingSongs(
        from: 'old',
        to: 'new',
        initialSongs: [song('old')],
      );
      final container = await _loaded(songs);
      await songs.rename();
      final hold = songs.holdDelete = Completer<void>();

      final deleting = container
          .read(repertoireProvider.notifier)
          .deleteSong('old');
      container.invalidate(repertoireProvider);
      await container.read(repertoireProvider.future);
      hold.complete();

      expect(await deleting, isNotNull);
      await container.read(repertoireProvider.future);
      expect(_keys(container), ['new:G']);
    },
  );
  renamedSongTests();
  test('a refused write keeps the list and hands the failure back', () async {
    final container = ProviderContainer(
      overrides: [
        songRepositoryProvider.overrideWithValue(
          _RefusingSongs(initialSongs: [song('a'), song('b')]),
        ),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(repertoireProvider.notifier);
    expect((await container.read(repertoireProvider.future)).length, 2);

    final updated = await notifier.updateSong(song('a', key: 'A'));
    expect(updated?.errorCode, BackendErrorCode.notOwner);
    expect(container.read(repertoireProvider).hasError, isFalse);
    expect(container.read(repertoireProvider).value!.first.key, 'G');

    final added = await notifier.addSong(song('c'));
    expect(added, isNotNull);
    expect(container.read(repertoireProvider).value!.map((s) => s.id), [
      'a',
      'b',
    ]);

    final deleted = await notifier.deleteSong('a');
    expect(deleted, isNotNull);
    expect(container.read(repertoireProvider).value, hasLength(2));
  });

  group('overlapping writes: a failure reverts only its own song', () {
    late _ManualSongs repository;
    late ProviderContainer container;
    late Repertoire notifier;

    setUp(() async {
      repository = _ManualSongs(initialSongs: [song('a'), song('b')]);
      container = await _loaded(repository);
      notifier = container.read(repertoireProvider.notifier);
    });

    test('update', () async {
      final first = notifier.updateSong(song('a', key: 'A'));
      final second = notifier.updateSong(song('b', key: 'B'));
      repository.saves[1].complete(true);
      expect(await second, isNull);
      repository.saves[0].complete(false);
      expect(await first, isNotNull);
      expect(_keys(container), ['a:G', 'b:B']);
    });

    test('add', () async {
      final first = notifier.addSong(song('c'));
      final second = notifier.addSong(song('d'));
      repository.saves[1].complete(true);
      await second;
      repository.saves[0].complete(false);
      await first;
      expect(_keys(container), ['a:G', 'b:G', 'd:G']);
    });

    test('delete', () async {
      final first = notifier.deleteSong('a');
      final second = notifier.updateSong(song('b', key: 'B'));
      repository.saves[0].complete(true);
      await second;
      repository.deletes[0].complete(false);
      expect(await first, isNotNull);
      expect(_keys(container), ['a:G', 'b:B']);
    });

    test('a refused add of a stored id keeps the stored song', () async {
      final added = notifier.addSong(song('a', key: 'E'));
      expect(_keys(container), ['a:E', 'b:G']);
      repository.saves[0].complete(false);
      await added;
      expect(_keys(container), ['a:G', 'b:G']);
    });
  });

  group('a reload and a write: whichever finishes first', () {
    late _ManualReads repository;
    late ProviderContainer container;
    late Repertoire notifier;

    setUp(() async {
      repository = _ManualReads(initialSongs: [song('a'), song('b')]);
      container = await _loaded(repository);
      notifier = container.read(repertoireProvider.notifier);
    });

    /// Starts a reload; complete the result to let it end.
    Future<Completer<void>> reload() async {
      final read = repository.holdNext = Completer<void>();
      container.invalidate(repertoireProvider);
      container.read(repertoireProvider);
      await pumpEventQueue();
      return read;
    }

    Future<void> finish(Completer<void> read) async {
      read.complete();
      await pumpEventQueue();
    }

    test('a reload that ends before the save', () async {
      final added = notifier.addSong(song('c'));
      await finish(await reload());
      repository.saves[0].complete(true);
      await added;
      await pumpEventQueue();
      expect(_keys(container), ['a:G', 'b:G', 'c:G']);
    });

    test('a reload that starts before the add and ends after it', () async {
      final read = await reload();
      final added = notifier.addSong(song('c'));
      repository.saves[0].complete(true);
      await added;
      await finish(read);
      expect(_keys(container), ['a:G', 'b:G', 'c:G']);
    });

    test('a reload that starts during the save and ends after it', () async {
      final added = notifier.addSong(song('c'));
      final read = await reload();
      repository.saves[0].complete(true);
      await added;
      await finish(read);
      expect(_keys(container), ['a:G', 'b:G', 'c:G']);
    });

    test('a delete that finishes while a reload is reading', () async {
      final read = await reload();
      final deleted = notifier.deleteSong('a');
      repository.deletes[0].complete(true);
      await deleted;
      await finish(read);
      expect(_keys(container), ['b:G']);
    });

    test('an import that finishes while a reload is reading', () async {
      final read = await reload();
      final imported = notifier.importSongs([song('c')]);
      repository.saves[0].complete(true);
      await imported;
      await finish(read);
      expect(_keys(container), ['a:G', 'b:G', 'c:G']);
    });

    test('a song deleted during its add stays deleted', () async {
      final added = notifier.addSong(song('c'));
      final deleted = notifier.deleteSong('c');
      repository.saves[0].complete(true);
      await added;
      repository.deletes[0].complete(true);
      await deleted;
      await pumpEventQueue();
      expect(_keys(container), ['a:G', 'b:G']);
    });

    test('a delete of a song that turns out to be gone', () async {
      final read = await reload();
      // Gone behind the list's back, then refused as not found.
      final removed = repository.deleteSong('a');
      repository.deletes[0].complete(true);
      await removed;
      final deleted = notifier.deleteSong('a');
      repository.deletes[1].complete(false);
      expect(await deleted, isNull);
      await finish(read);
      expect(_keys(container), ['b:G']);
    });

    test('a refused write during a reload reverts only its song', () async {
      final read = await reload();
      final first = notifier.updateSong(song('a', key: 'A'));
      final second = notifier.updateSong(song('b', key: 'B'));
      repository.saves[1].complete(true);
      await second;
      repository.saves[0].complete(false);
      expect(await first, isNotNull);
      await finish(read);
      expect(_keys(container), ['a:G', 'b:B']);
    });
  });

  test('deleting a song that is already gone leaves no ghost', () async {
    final repository = InMemorySongRepository(initialSongs: const []);
    final gone = _GoneSongs(repository);
    final other = ProviderContainer(
      overrides: [songRepositoryProvider.overrideWithValue(gone)],
    );
    addTearDown(other.dispose);
    other.listen(repertoireProvider, (_, _) {});
    await other.read(repertoireProvider.future);
    expect(other.read(repertoireProvider).value, hasLength(1));

    final failure = await other
        .read(repertoireProvider.notifier)
        .deleteSong('a');

    expect(failure, isNull);
    expect(other.read(repertoireProvider).value, isEmpty);
  });

  test('a write before the list is loaded reloads it', () async {
    final container = ProviderContainer(
      overrides: [
        songRepositoryProvider.overrideWithValue(
          InMemorySongRepository(initialSongs: [song('a')]),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(repertoireProvider, (_, _) {});
    await container.read(repertoireProvider.notifier).addSong(song('c'));
    final songs = await container.read(repertoireProvider.future);
    expect(songs.map((s) => s.id), ['a', 'c']);
  });
}
