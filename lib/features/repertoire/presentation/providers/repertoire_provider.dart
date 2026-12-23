/// Battuta — Repertoire state management provider.
///
/// An [AsyncNotifier] powered by Riverpod code-generation that manages
/// the lifecycle of the song repertoire list. Handles loading, CRUD
/// operations, and search, exposing state as [AsyncValue<List<Song>>]
/// so the UI can react to loading / error / data states declaratively.
library;

import 'dart:async';

import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/repertoire/data/seed/repertoire_seeder.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/repositories/song_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'repertoire_provider.g.dart';

/// Provides the active [SongRepository] instance (backed by Drift SQLite).
final songRepositoryProvider = Provider<SongRepository>((ref) {
  return ref.watch(driftSongRepositoryProvider);
});

/// Provides all setlists managed through [SetlistsNotifier].
final setlistsProvider = AsyncNotifierProvider<SetlistsNotifier, List<Setlist>>(
  SetlistsNotifier.new,
);

class SetlistsNotifier extends AsyncNotifier<List<Setlist>> {
  @override
  FutureOr<List<Setlist>> build() async {
    final repo = ref.watch(setlistRepositoryProvider);
    final result = await repo.getAllSetlists();
    return result.fold((failure) => throw failure, (setlists) => setlists);
  }

  Future<void> createSetlist(Setlist setlist) async {
    final repo = ref.read(setlistRepositoryProvider);
    final res = await repo.saveSetlist(setlist);
    res.fold((failure) => throw failure, (_) => ref.invalidateSelf());
  }

  /// The last write to an existing setlist, or `null` when none is running.
  Future<void>? _lastWrite;

  /// Runs writes to existing setlists one at a time, a failed one included.
  Future<void> _inTurn(Future<void> Function() write) {
    final previous = _lastWrite;
    final run = previous == null ? write() : previous.then((_) => write());
    final tail = run.then<void>((_) {}, onError: (Object _) {});
    _lastWrite = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_lastWrite, tail)) _lastWrite = null;
      }),
    );
    return run;
  }

  /// Applies [apply] to the setlist as it is stored when its turn comes, saves
  /// it and reloads the list. Returning the setlist it was given saves nothing.
  ///
  /// Throws [SetlistGoneException] when [id] is not stored: a change never
  /// creates a setlist.
  Future<void> change(String id, Setlist Function(Setlist) apply) =>
      _inTurn(() async {
        final repo = ref.read(setlistRepositoryProvider);
        // Not `getSetlistById`: it fails alike for "missing" and "unreadable".
        final stored = (await repo.getAllSetlists()).fold(
          (failure) => throw failure,
          (setlists) => setlists.where((s) => s.id == id).firstOrNull,
        );
        if (stored == null) {
          if (ref.mounted) ref.invalidateSelf();
          throw const SetlistGoneException();
        }
        final changed = apply(stored);
        if (!identical(changed, stored)) {
          final res = await repo.saveSetlist(
            changed.copyWith(
              items: [
                for (final (index, item) in changed.items.indexed)
                  item.copyWith(orderIndex: index),
              ],
              updatedAt: DateTime.now(),
            ),
          );
          res.fold((failure) => throw failure, (_) {});
        }
        if (ref.mounted) ref.invalidateSelf();
      });

  /// [change] for the songs alone. Returning the list it was given saves
  /// nothing.
  Future<void> changeItems(
    String id,
    List<SetlistItem> Function(List<SetlistItem>) apply,
  ) => change(id, (setlist) {
    final items = apply(setlist.items);
    return identical(items, setlist.items)
        ? setlist
        : setlist.copyWith(items: items);
  });

  /// Appends [item] unless the setlist already has its song, under the id the
  /// caller holds or the one the first sync renamed it to.
  Future<void> addItem(String id, SetlistItem item) {
    final renames = ref.read(appDatabaseProvider).renamedSongIds;
    return changeItems(id, (items) {
      final songIds = {item.songId, renames[item.songId]};
      return items.any((i) => songIds.contains(i.songId))
          ? items
          : [...items, item];
    });
  }

  /// Waits its turn too: a save that ended after it would bring the setlist
  /// back.
  Future<void> deleteSetlist(String id) => _inTurn(() async {
    final repo = ref.read(setlistRepositoryProvider);
    final res = await repo.deleteSetlist(id);
    res.fold((failure) => throw failure, (_) {
      if (ref.mounted) ref.invalidateSelf();
    });
  });
}

/// The setlist a change was meant for is not stored any more.
class SetlistGoneException implements Exception {
  const SetlistGoneException();
}

/// Provides a single [Setlist] by its [id].
final setlistByIdProvider = FutureProvider.family<Setlist?, String>((
  ref,
  id,
) async {
  final setlists = ref.watch(setlistsProvider).value;
  if (setlists != null) {
    final cached = setlists.where((s) => s.id == id).firstOrNull;
    if (cached != null) return cached;
  }
  final repository = ref.watch(setlistRepositoryProvider);
  final result = await repository.getSetlistById(id);
  return result.fold((failure) => throw failure, (setlist) => setlist);
});

/// Provides a single [Song] by its [id].
final songByIdProvider = FutureProvider.family<Song?, String>((ref, id) async {
  final repertoire = ref.watch(repertoireProvider).value;
  if (repertoire != null) {
    final cached = repertoire.where((s) => s.id == id).firstOrNull;
    if (cached != null) return cached;
  }
  final repository = ref.watch(songRepositoryProvider);
  final result = await repository.getSongById(id);
  // A version that is gone (a sync removed it) is "no song", not an error.
  return result.fold(
    (failure) => failure.errorCode == BackendErrorCode.versionNotFound
        ? null
        : throw failure,
    (song) => song,
  );
});

/// Provides the current repertoire list and exposes mutation methods.
///
/// Usage in a widget:
/// ```dart
/// final repertoire = ref.watch(repertoireProvider);
/// repertoire.when(
///   data: (songs) => SongListView(songs: songs),
///   loading: () => const CircularProgressIndicator(),
///   error: (e, st) => ErrorMessage(e),
/// );
/// ```
@riverpod
class Repertoire extends _$Repertoire {
  /// Reads of [build] that have not answered yet.
  int _reading = 0;

  /// Loads all songs from the repository on first access.
  @override
  Future<List<Song>> build() async {
    final repository = ref.watch(songRepositoryProvider);
    _reading++;
    try {
      final result = await repository.getAllSongs();
      return result.fold<List<Song>>(
        (failure) => throw failure,
        (songs) => songs,
      );
    } finally {
      _reading--;
    }
  }

  /// A read still under way may have started before the last write: its older
  /// list is dropped and the songs are read again.
  void _rereadIfReading() {
    if (_reading > 0) ref.invalidateSelf();
  }

  /// Adds a new [song] to the repertoire, or replaces the one with its id.
  ///
  /// Optimistically updates the local state and rolls back on failure,
  /// returning the failure (the list is never replaced by an error).
  Future<Failure?> addSong(Song song) => _write(song, isNew: true);

  /// Imports multiple [songs] into the database and refreshes state.
  /// Returns the count of saved songs, the ones that were not saved and why
  /// the first of those failed.
  Future<({int saved, List<Song> unsaved, Failure? failure})> importSongs(
    List<Song> songs,
  ) async {
    final repository = ref.read(songRepositoryProvider);
    final savedSongs = <Song>[];
    final unsaved = <Song>[];
    Failure? firstFailure;
    for (final song in songs) {
      final res = await repository.saveSong(song);
      res.fold((failure) {
        firstFailure ??= failure;
        unsaved.add(song);
      }, savedSongs.add);
    }
    if (ref.mounted) {
      // A song the first sync renamed may still be listed under its old id:
      // it was saved under another id than asked, or the caller already had
      // the new one and the list does not.
      final asked = {for (final s in songs) s.id};
      final listed = {for (final s in state.value ?? const <Song>[]) s.id};
      final renamed = savedSongs.any(
        (s) =>
            !asked.contains(s.id) ||
            !listed.contains(s.id) &&
                ref
                    .read(appDatabaseProvider)
                    .renamedSongIds
                    .containsValue(s.id),
      );
      if (state.hasValue && !renamed) {
        final current = state.value ?? [];
        final currentMap = {for (final s in current) s.id: s};
        for (final s in savedSongs) {
          currentMap[s.id] = s;
        }
        state = AsyncData(currentMap.values.toList());
        _rereadIfReading();
      } else {
        ref.invalidateSelf();
      }
    }
    return (saved: savedSongs.length, unsaved: unsaved, failure: firstFailure);
  }

  /// Updates an existing [song] in the repertoire.
  ///
  /// Replaces the song with a matching [Song.id] in the local state. With
  /// [opened], the song the page was filled with, nothing newer is replaced:
  /// see [SongRepository.saveSongIfUnchanged].
  Future<Failure?> updateSong(Song song, {Song? opened}) =>
      _write(song, isNew: false, opened: opened);

  /// Removes the song with the given [songId] from the repertoire.
  ///
  /// A failure restores only that song. One that turns out to be gone already
  /// is not a failure.
  Future<Failure?> deleteSong(String songId) async {
    final repository = ref.read(songRepositoryProvider);
    final songs = state.value;
    final index = songs?.indexWhere((s) => s.id == songId) ?? -1;
    final previous = index < 0 ? null : songs![index];

    // Optimistic removal
    if (songs != null) state = AsyncData(_without(songs, songId));

    final error = (await repository.deleteSong(songId)).getLeft().toNullable();
    if (error == null) {
      if (ref.mounted) {
        // The list was not loaded, or does not know this id (the song was
        // renamed): there was nothing to remove it from.
        if (index < 0) ref.invalidateSelf();
        _removeDeleted(songId);
        _forget(songId);
      }
      return null;
    }

    final stored = await repository.getSongById(songId);
    final gone =
        stored.getLeft().toNullable()?.errorCode ==
        BackendErrorCode.versionNotFound;
    final result = gone ? null : error;
    if (!ref.mounted) return result;
    if (gone) {
      _removeDeleted(songId);
      _forget(songId);
    }
    final renamed = stored.fold((_) => false, (s) => s.id != songId);
    if (songs == null || renamed) {
      ref.invalidateSelf();
    } else if (!gone && previous != null) {
      final restored = stored.getOrElse((_) => previous);
      _patch(
        (list) => list.any((s) => s.id == songId)
            ? list
            : ([...list]..insert(index.clamp(0, list.length), restored)),
      );
    }
    return result;
  }

  /// Takes a deleted song out again: a reload or its own add may have put it
  /// back while the delete was running.
  void _removeDeleted(String songId) {
    _patch((list) => _without(list, songId));
    _rereadIfReading();
  }

  /// The song is gone from the database: whoever read it while the delete was
  /// still running reads again. Through the container, because
  /// `songByIdProvider` watches this provider and `ref.invalidate` would throw
  /// a CircularDependencyError.
  void _forget(String songId) =>
      ref.container.invalidate(songByIdProvider(songId));

  /// Saves [song], touching only its own entry in the list: other writes may
  /// be under way, and a failed one must not undo them.
  Future<Failure?> _write(
    Song song, {
    required bool isNew,
    Song? opened,
  }) async {
    final repository = ref.read(songRepositoryProvider);
    // `null`: the list is not loaded, so it is reloaded instead of patched.
    final songs = state.value;
    final previous = songs?.where((s) => s.id == song.id).firstOrNull;

    // Optimistic update
    if (songs != null) {
      state = AsyncData(
        previous == null && isNew ? [...songs, song] : _replaced(songs, song),
      );
    }

    Song? saved;
    Failure? error;
    final result = opened == null
        ? await repository.saveSong(song)
        : await repository.saveSongIfUnchanged(song, opened: opened);
    result.fold((failure) => error = failure, (value) => saved = value);
    if (!ref.mounted) return error;
    if (songs == null) {
      ref.invalidateSelf();
      return error;
    }
    if (saved case final value?) {
      // Saved under the id a sync renamed it to: the list is read again.
      if (value.id != song.id) {
        ref.invalidateSelf();
        return null;
      }
      _patch(
        (list) => isNew && !list.any((s) => s.id == value.id)
            // A reload that ended before the save listed the songs without it.
            ? [...list, value]
            : _replaced(list, value),
      );
      _rereadIfReading();
      return null;
    }

    // Show what is really stored.
    final stored = await repository.getSongById(song.id);
    if (!ref.mounted) return error;
    if (stored.fold((_) => false, (s) => s.id != song.id)) {
      ref.invalidateSelf();
      return error;
    }
    stored.fold((failure) {
      if (failure.errorCode == BackendErrorCode.versionNotFound) {
        _patch((list) => _without(list, song.id));
      } else if (previous != null) {
        _patch((list) => _replaced(list, previous));
      } else if (isNew) {
        _patch((list) => _without(list, song.id));
      }
    }, (value) => _patch((list) => _replaced(list, value)));
    return error;
  }

  void _patch(List<Song> Function(List<Song>) change) {
    final songs = state.value;
    if (songs != null) state = AsyncData(change(songs));
  }

  static List<Song> _replaced(List<Song> songs, Song song) => [
    for (final s in songs)
      if (s.id == song.id) song else s,
  ];

  static List<Song> _without(List<Song> songs, String id) => [
    for (final s in songs)
      if (s.id != id) s,
  ];

  /// Filters the repertoire by [query], matching title, artist, or tags.
  ///
  /// Replaces the current state with the search results. Pass an empty
  /// string to reload the full list.
  Future<void> searchSongs(String query) async {
    final repository = ref.read(songRepositoryProvider);

    state = const AsyncLoading();

    final result = query.isEmpty
        ? await repository.getAllSongs()
        : await repository.searchSongs(query);

    state = result.fold(
      (failure) => AsyncError(failure, StackTrace.current),
      AsyncData.new,
    );
  }

  /// Seeds sample songs and default setlists into the SQLite database.
  Future<void> seedSampleData() async {
    final songRepo = ref.read(songRepositoryProvider);
    final setlistRepo = ref.read(setlistRepositoryProvider);
    await RepertoireSeeder.seedIfEmpty(
      songRepo: songRepo,
      setlistRepo: setlistRepo,
    );
    ref.invalidateSelf();
    ref.invalidate(setlistsProvider);
  }
}
