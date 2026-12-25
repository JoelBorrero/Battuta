/// Battuta — Score repository interface.
///
/// Defines the contract for offline Score tree persistence, retrieval,
/// and live streaming.
library;

import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:fpdart/fpdart.dart';

/// What tells one stored state of a song's notes from another. A sync that only
/// records its own upload leaves it as it was.
typedef NotesRevision = ({int editedAtMs, String sectionsJson});

/// The notes of a song as stored on this device.
class StoredNotes {
  const StoredNotes({required this.score, required this.revision});

  final Score score;
  final NotesRevision revision;

  @override
  bool operator ==(Object other) =>
      other is StoredNotes &&
      other.revision == revision &&
      other.score == score;

  @override
  int get hashCode => Object.hash(revision, score.id);
}

/// What tells the cloud copy that was shown from a newer one.
typedef CloudNotesRevision = ({String id, String updatedAt});

/// The other copy of a song's notes: the one in the cloud, while this device
/// holds different ones.
class CloudNotes {
  const CloudNotes({
    required this.score,
    required this.editedAt,
    required this.revision,
  });

  final Score score;
  final DateTime editedAt;
  final CloudNotesRevision revision;

  @override
  bool operator ==(Object other) =>
      other is CloudNotes &&
      other.revision == revision &&
      other.editedAt == editedAt &&
      other.score == score;

  @override
  int get hashCode => Object.hash(revision, editedAt);
}

/// What the app knows about the notes of a song.
class SongNotes {
  const SongNotes({
    this.stored,
    this.cloud,
    this.mayBeMissing = false,
    this.mismatch = false,
    this.cloudWaits = false,
  });

  /// This device's notes, `null` when it has none.
  final StoredNotes? stored;

  /// The cloud's copy, `null` unless the user has to choose between the two.
  final CloudNotes? cloud;

  /// The song is synced, has no notes here, and the sync has not looked for
  /// them yet: another device may have written some.
  final bool mayBeMissing;

  /// The [stored] notes don't fit the song they were read with.
  final bool mismatch;

  /// A cloud copy waits for the user to choose, even one that can't be read
  /// and so is no [cloud].
  final bool cloudWaits;

  @override
  bool operator ==(Object other) =>
      other is SongNotes &&
      other.stored == stored &&
      other.cloud == cloud &&
      other.mayBeMissing == mayBeMissing &&
      other.mismatch == mismatch &&
      other.cloudWaits == cloudWaits;

  @override
  int get hashCode =>
      Object.hash(stored, cloud, mayBeMissing, mismatch, cloudWaits);
}

/// Stored notes that can't be decoded: their revision, so that they can be
/// replaced, and the cloud copy as [SongNotes.cloudWaits] and [SongNotes.cloud]
/// tell it.
typedef UnreadableNotes = ({
  NotesRevision revision,
  bool cloudWaits,
  CloudNotes? cloud,
});

/// Abstract contract for score CRUD and song-linked storage.
abstract class ScoreRepository {
  /// Retrieves a Score by its [id].
  Future<Either<Failure, Score>> getScoreById(String id);

  /// Retrieves the Score associated with a specific [songId].
  Future<Either<Failure, Score?>> getScoreBySongId(String songId);

  /// The notes of the song [songId] on this device, and the other copy if the
  /// user has to choose.
  Future<Either<Failure, SongNotes>> getNotes(String songId);

  /// The notes of [songId] when they are stored here and can't be decoded,
  /// which is why [getNotes] fails; `null` otherwise.
  Future<Either<Failure, UnreadableNotes?>> unreadableNotes(String songId);

  /// [getNotes], again after every change.
  Stream<SongNotes> watchNotes(String songId);

  /// How many songs of the account have two copies of their notes.
  Stream<int> watchConflictCount();

  /// Keeps one of the two copies of the notes of [songId]: this device's
  /// ([keepMine], it replaces the cloud's on the next sync) or the cloud's.
  ///
  /// Nothing is written unless both copies are still the [shown] ones
  /// (`notes_changed`). It fails with `not_owner` for a song of somebody else.
  Future<Either<Failure, void>> resolveConflict(
    String songId, {
    required bool keepMine,
    required SongNotes shown,
  });

  /// Stores the notes of [score] for the song [songId], written for the chords
  /// [writtenFor].
  ///
  /// Nothing is written unless the stored revision is still [expected] (`null`:
  /// the song had no notes) and the chord basis of the song is still
  /// [currentBasis]: it fails with `notes_changed` or `chords_changed`. It
  /// fails with `version_not_found` when the song is gone and with `not_owner`
  /// when it belongs to somebody else.
  Future<Either<Failure, StoredNotes>> saveNotes(
    String songId,
    Score score, {
    required NotesRevision? expected,
    required Map<String, Object?> currentBasis,
    required Map<String, Object?> writtenFor,
  });

  /// Saves the song [songId] with [saveSong] and, in the same transaction, its
  /// notes moved to the chords it then has: both are written, or neither.
  ///
  /// Like [saveNotes], nothing is written unless the stored revision is still
  /// [expected] (`notes_changed`) and the chord basis of the stored song is
  /// still [currentBasis] (`chords_changed`).
  Future<Either<Failure, Song>> saveSongWithNotes(
    String songId, {
    required Score notes,
    required NotesRevision expected,
    required Map<String, Object?> currentBasis,
    required Future<Either<Failure, Song>> Function() saveSong,
  });

  /// Persists a [score], optionally linking it to [songId].
  Future<Either<Failure, Score>> saveScore(Score score, {String? songId});

  /// Deletes a Score identified by [id].
  Future<Either<Failure, void>> deleteScore(String id);

  /// Emits updates for the Score identified by [id].
  Stream<Score?> watchScore(String id);
}
