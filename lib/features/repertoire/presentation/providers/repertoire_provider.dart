/// Battuta — Repertoire state management provider.
///
/// An [AsyncNotifier] powered by Riverpod code-generation that manages
/// the lifecycle of the song repertoire list. Handles loading, CRUD
/// operations, and search, exposing state as [AsyncValue<List<Song>>]
/// so the UI can react to loading / error / data states declaratively.
library;

import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/repertoire/data/seed/repertoire_seeder.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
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

  Future<void> deleteSetlist(String id) async {
    final repo = ref.read(setlistRepositoryProvider);
    final res = await repo.deleteSetlist(id);
    res.fold((failure) => throw failure, (_) => ref.invalidateSelf());
  }

  Future<void> updateSetlist(Setlist setlist) async {
    final repo = ref.read(setlistRepositoryProvider);
    final res = await repo.saveSetlist(setlist);
    res.fold((failure) => throw failure, (_) => ref.invalidateSelf());
  }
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
      if (state.hasValue) {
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
  /// Replaces the song with a matching [Song.id] in the local state.
  Future<Failure?> updateSong(Song song) => _write(song, isNew: false);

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
        // The list was not loaded: there was nothing to remove it from.
        if (songs == null) ref.invalidateSelf();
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
    if (songs == null) {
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
  Future<Failure?> _write(Song song, {required bool isNew}) async {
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
    (await repository.saveSong(song))
        .fold((failure) => error = failure, (value) => saved = value);
    if (!ref.mounted) return error;
    if (songs == null) {
      ref.invalidateSelf();
      return error;
    }
    if (saved case final value?) {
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
