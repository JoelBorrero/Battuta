/// Battuta — Score repository interface.
///
/// Defines the contract for offline Score tree persistence, retrieval,
/// and live streaming.
library;

import 'package:battuta/core/errors/failures.dart';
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
}

/// Abstract contract for score CRUD and song-linked storage.
abstract class ScoreRepository {
  /// Retrieves a Score by its [id].
  Future<Either<Failure, Score>> getScoreById(String id);

  /// Retrieves the Score associated with a specific [songId].
  Future<Either<Failure, Score?>> getScoreBySongId(String songId);

  /// The notes of the song [songId] on this device, `null` when it has none.
  Future<Either<Failure, StoredNotes?>> getNotes(String songId);

  /// [getNotes], again after every change.
  Stream<StoredNotes?> watchNotes(String songId);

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

  /// Persists a [score], optionally linking it to [songId].
  Future<Either<Failure, Score>> saveScore(Score score, {String? songId});

  /// Deletes a Score identified by [id].
  Future<Either<Failure, void>> deleteScore(String id);

  /// Emits updates for the Score identified by [id].
  Stream<Score?> watchScore(String id);
}
