/// Battuta — Song repository interface.
///
/// Defines the contract for song persistence operations. Concrete
/// implementations (e.g., local database, remote API) live in the
/// `data` layer and are injected via Riverpod.
///
/// All fallible operations return `Either<Failure, T>` from **fpdart**
/// for explicit, composable error handling.
library;

import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_visibility.dart';
import 'package:collection/collection.dart';
import 'package:fpdart/fpdart.dart';

/// [next] with the [stored] title and artist wherever it still has the ones of
/// [opened]: they belong to the song, not to this version.
Song keepStoredNames(Song next, {required Song opened, required Song stored}) =>
    next.copyWith(
      title: next.title.trim() == opened.title.trim()
          ? stored.title
          : next.title,
      artist: next.artist.trim() == opened.artist.trim()
          ? stored.artist
          : next.artist,
    );

/// Whether saving [next] over [stored] would replace something the song got
/// since [opened] was read. [next] has been through [keepStoredNames]. Sharing
/// and sync stamps are not content.
bool replacesNewerContent(
  Song next, {
  required Song opened,
  required Song stored,
  required String? account,
}) {
  const equality = DeepCollectionEquality();
  bool lost(Object? Function(Song song) field) =>
      !equality.equals(field(stored), field(opened)) &&
      !equality.equals(field(stored), field(next));

  return lost((s) => s.key) ||
      lost((s) => s.tempo) ||
      lost((s) => s.timeSignature) ||
      lost((s) => s.sections) ||
      lost((s) => s.tags) ||
      lost((s) => s.notes) ||
      // A save keeps the names it cannot change.
      stored.canEditTitleBy(account) &&
          (lost((s) => s.title) || lost((s) => s.artist));
}

/// Abstract interface for song CRUD and query operations.
///
/// Implementations must handle mapping between domain entities and
/// their persistence representation (DTOs, database rows, etc.).
abstract class SongRepository {
  /// Returns every song in the repertoire.
  ///
  /// On failure, the [Left] side contains a [Failure] describing the error.
  Future<Either<Failure, List<Song>>> getAllSongs();

  /// Retrieves a single song by its unique [id].
  ///
  /// Returns [Left] with a [NotFoundFailure] if no song matches.
  Future<Either<Failure, Song>> getSongById(String id);

  /// The song [id], `null` while there is none, again whenever it changes.
  ///
  /// It is read as the account signed in now. While nobody is signed in it is
  /// read as the last account signed in since the stream was opened, and only
  /// if the song was emitted under it: a sign-out takes nothing away, and
  /// shows nothing new. Another account signing in forgets the previous one.
  ///
  /// A failed read is skipped while the last value was a song.
  Stream<Song?> watchSong(String id);

  /// Persists [song], creating or updating as appropriate.
  ///
  /// Returns the saved [Song] (which may include server-assigned fields)
  /// on success.
  Future<Either<Failure, Song>> saveSong(Song song);

  /// [saveSong] for a page that was filled with [opened]. Fails with
  /// `song_changed`, writing nothing, when the stored song got something since
  /// that [song] would replace. A title or artist the page did not change stays
  /// as stored. A song that is not stored any more is saved.
  Future<Either<Failure, Song>> saveSongIfUnchanged(
    Song song, {
    required Song opened,
  });

  /// Changes who can see an owned version: its [label], [visibility] and the
  /// organizations it is shared with. Works offline: the next sync pushes the
  /// change. Shares only apply to [SongVisibility.organizations]; any other
  /// visibility clears them. Arguments left `null` keep their value.
  ///
  /// Fails with `not_owner` for versions of other users.
  Future<Either<Failure, Song>> updateSharing(
    String id, {
    String? label,
    SongVisibility? visibility,
    List<String>? sharedOrganizationIds,
  });

  /// Attaches my version [id] to another song (the work), whose id, title,
  /// artist and creator are given. The version then shows the song's title and
  /// artist. Works offline: the next sync applies the move on the backend
  /// (which drops the old song when it is left without versions).
  ///
  /// Fails with `not_owner` for versions of other users.
  Future<Either<Failure, Song>> moveToSong(
    String id, {
    required String songWorkId,
    required String title,
    required String artist,
    String? songCreatorId,
  });

  /// Permanently deletes the song identified by [id].
  Future<Either<Failure, void>> deleteSong(String id);

  /// Searches songs by [query] matching title, artist, or tags.
  Future<Either<Failure, List<Song>>> searchSongs(String query);

  /// Emits the full song list whenever it changes.
  ///
  /// Useful for reactive UI updates without manual refresh.
  Stream<List<Song>> watchAllSongs();

  /// Emits how many versions the account owns that have reached the server,
  /// whenever that changes. Zero in local mode.
  Stream<int> watchUploadedCount();
}
