/// Battuta — Offline SQLite score repository implementation.
///
/// Implements [ScoreRepository] backed by Drift embedded database,
/// guaranteeing 100% offline persistence and lossless retrieval of
/// complete Score domain trees (Section, Measure, NoteEvent, ChordSymbol).
library;

import 'dart:convert';

import 'package:battuta/core/database/account_scoped_stream.dart';
import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/organizations/domain/repositories/account_session.dart';
import 'package:battuta/features/repertoire/data/repositories/song_row_mapper.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/score/domain/entities/section.dart';
import 'package:battuta/features/score/domain/entities/time_signature.dart';
import 'package:battuta/features/score/domain/repositories/score_repository.dart';
import 'package:battuta/features/sync/data/local_data_claim.dart';
import 'package:battuta/features/sync/data/sync_mappers.dart';
import 'package:battuta/features/sync/domain/services/sync_policy.dart';
import 'package:drift/drift.dart';
import 'package:fpdart/fpdart.dart';
import 'package:uuid/uuid.dart';

/// The id of the first notes of the song [songId]: the same on every device. A
/// song whose id is not a UUID yet cannot have one.
String firstNotesId(String songId) => SyncPolicy.isUuid(songId)
    ? const Uuid().v5(Namespace.url.value, songId)
    : 'score-$songId';

/// Concrete [ScoreRepository] backed by [AppDatabase].
///
/// A score belongs to the song version named by its `songId`. Scores of
/// versions owned by somebody else are read-only (`not_owner`), and their
/// unsynced rows (another account's on a shared device) are never read by song.
/// A song can have more than one row: see [_rowOfSong].
///
/// Deleting a score that already reached the backend leaves a tombstone until
/// the cloud sync has pushed the deletion.
class DriftScoreRepository implements ScoreRepository {
  /// Creates a [DriftScoreRepository] with the given [AppDatabase].
  DriftScoreRepository(this.db, {this._session});

  /// The underlying Drift SQLite database.
  final AppDatabase db;
  final AccountSession? _session;

  /// Whether the version [songId] belongs to somebody else.
  Future<bool> _isForeignVersion(String? songId) async {
    if (songId == null) return false;
    final song = await (db.select(
      db.songs,
    )..where((t) => t.id.equals(songId))).getSingleOrNull();
    return song != null && _isForeign(song);
  }

  bool _isForeign(SongEntry song) {
    final account = _session?.userId;
    return (song.ownerId != null && song.ownerId != account) ||
        (song.accountId != null && song.accountId != account);
  }

  Future<SongEntry?> _songRow(String id) =>
      (db.select(db.songs)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// The one row that stands for the notes of the song [songId]: unsynced
  /// first, then the latest edit, then the id.
  Future<ScoreEntry?> _rowOfSong(String songId) async {
    final song = await _songRow(songId);
    final foreign = song != null && _isForeign(song);
    final query = db.select(db.scores)
      ..where((t) => t.songId.equals(songId) & t.deletedAt.isNull())
      ..orderBy([
        (t) => OrderingTerm.desc(t.isDirty),
        (t) => OrderingTerm.desc(t.editedAtMs),
        (t) => OrderingTerm.asc(t.id),
      ])
      ..limit(1);
    if (foreign) query.where((t) => t.isDirty.equals(false));
    return query.getSingleOrNull();
  }

  /// [_rowOfSong] of the id the song has now.
  Future<ScoreEntry?> _rowOfCurrentSong(String songId) =>
      db.transaction(() async => _rowOfSong(await db.currentSongId(songId)));

  /// Read without decoding: a row that can't be has a revision too.
  NotesRevision _revisionOf(ScoreEntry row) =>
      (editedAtMs: row.editedAtMs, sectionsJson: row.sectionsJson);

  StoredNotes _rowToNotes(ScoreEntry row) =>
      StoredNotes(score: _rowToScore(row), revision: _revisionOf(row));

  /// The record of a cloud copy of the notes of [song] that waits for the
  /// account signed in.
  Future<Map<String, dynamic>?> _conflictOf(SongEntry? song, String id) async {
    final account = _session?.userId;
    if (account == null || song == null || _isForeign(song)) return null;
    return _record(account, CacheKind.scoreConflict, id);
  }

  Future<SongNotes> _readNotes(String songId) => db.transaction(() async {
    final id = await db.currentSongId(songId);
    final row = await _rowOfSong(id);
    final stored = row == null ? null : _rowToNotes(row);
    final account = _session?.userId;
    final song = await _songRow(id);
    // Against the song as read here: a list on screen may still be older.
    final mismatch =
        stored != null &&
        song != null &&
        fittedScore(songFromRow(song), stored.score) == null;
    if (account == null || song == null || _isForeign(song)) {
      return SongNotes(
        stored: stored,
        mismatch: mismatch,
        mayBeMissing:
            stored == null &&
            account != null &&
            song?.remoteUpdatedAt != null &&
            await _record(account, CacheKind.scoresChecked, id) == null,
      );
    }
    final conflict = await _conflictOf(song, id);
    return SongNotes(
      stored: stored,
      mismatch: mismatch,
      cloud: conflict == null ? null : _readableCloudNotes(conflict),
      cloudWaits: conflict != null,
      mayBeMissing:
          stored == null &&
          song.remoteUpdatedAt != null &&
          await _record(account, CacheKind.scoresChecked, id) == null,
    );
  });

  /// A cache record of [account], decoded.
  Future<Map<String, dynamic>?> _record(
    String account,
    String kind,
    String id,
  ) async {
    final row =
        await (db.select(db.cacheRecords)..where(
              (t) =>
                  t.accountId.equals(account) &
                  t.recordKind.equals(kind) &
                  t.recordId.equals(id),
            ))
            .getSingleOrNull();
    return row == null ? null : jsonDecode(row.json) as Map<String, dynamic>;
  }

  /// [_cloudNotes], or null for a copy that can't be read: it stays recorded,
  /// and this device's notes are still shown.
  CloudNotes? _readableCloudNotes(Map<String, dynamic> record) {
    try {
      return _cloudNotes(record);
    } catch (_) {
      return null;
    }
  }

  /// The cloud score of a conflict record.
  CloudNotes _cloudNotes(Map<String, dynamic> record) {
    final row = scoreCompanionFromRemote(record);
    return CloudNotes(
      score: Score(
        id: row.id.value,
        title: row.title.value,
        composer: row.composer.value,
        artist: row.artist.value,
        timeSignature: TimeSignature.fromJson(
          jsonDecode(row.timeSignatureJson.value) as Map<String, dynamic>,
        ),
        keySignature: row.keySignature.value,
        tempo: row.tempo.value,
        sections: [
          for (final s in jsonDecode(row.sectionsJson.value) as List<dynamic>)
            Section.fromJson(s as Map<String, dynamic>),
        ],
        metadata: jsonDecode(row.metadataJson.value) as Map<String, dynamic>,
      ),
      editedAt: DateTime.fromMillisecondsSinceEpoch(row.editedAtMs.value),
      revision: (id: row.id.value, updatedAt: row.remoteUpdatedAt.value!),
    );
  }

  Failure _notOwner(String id) => BackendErrorCode.notOwner.failure(
    message: 'Score "$id" belongs to a version owned by another user.',
  );

  @override
  Future<Either<Failure, Score>> getScoreById(String id) async {
    try {
      final row =
          await (db.select(db.scores)
                ..where((t) => t.id.equals(id) & t.deletedAt.isNull()))
              .getSingleOrNull();
      if (row == null) {
        return Left(CacheFailure(message: 'Score with ID "$id" not found.'));
      }
      return Right(_rowToScore(row));
    } catch (e, st) {
      return Left(
        CacheFailure(
          message: 'Failed to retrieve score "$id": $e',
          stackTrace: st,
        ),
      );
    }
  }

  @override
  Future<Either<Failure, Score?>> getScoreBySongId(String songId) async {
    try {
      final row = await _rowOfCurrentSong(songId);
      if (row == null) {
        return const Right(null);
      }
      return Right(_rowToScore(row));
    } catch (e, st) {
      return Left(
        CacheFailure(
          message: 'Failed to retrieve score for song "$songId": $e',
          stackTrace: st,
        ),
      );
    }
  }

  @override
  Future<Either<Failure, Score>> saveScore(
    Score score, {
    String? songId,
  }) async {
    try {
      if (await _isForeignVersion(songId)) return Left(_notOwner(score.id));
      final existing = await _scoreRow(score.id);
      await _write(score, songId: songId, existing: existing);
      return Right(score);
    } catch (e, st) {
      return Left(
        CacheFailure(
          message: 'Failed to save score "${score.id}": $e',
          stackTrace: st,
        ),
      );
    }
  }

  @override
  Future<Either<Failure, SongNotes>> getNotes(String songId) async {
    try {
      return Right(await _readNotes(songId));
    } catch (e, st) {
      return Left(
        CacheFailure(
          message: 'Failed to retrieve notes of song "$songId": $e',
          stackTrace: st,
        ),
      );
    }
  }

  @override
  Future<Either<Failure, UnreadableNotes?>> unreadableNotes(
    String songId,
  ) async {
    try {
      return await db.transaction(() async {
        final id = await db.currentSongId(songId);
        final row = await _rowOfSong(id);
        if (row == null) return const Right(null);
        try {
          _rowToScore(row);
          return const Right(null);
        } catch (_) {
          final conflict = await _conflictOf(await _songRow(id), id);
          return Right((
            revision: _revisionOf(row),
            cloudWaits: conflict != null,
            cloud: conflict == null ? null : _readableCloudNotes(conflict),
          ));
        }
      });
    } catch (e, st) {
      return Left(
        CacheFailure(
          message: 'Failed to read the notes of song "$songId": $e',
          stackTrace: st,
        ),
      );
    }
  }

  @override
  Stream<SongNotes> watchNotes(String songId) => watchForAccount(
    _session,
    // Read again on every change: the song may be renamed or change owner.
    (_) => db
        .customSelect(
          'SELECT 1 AS notes_changed',
          readsFrom: {db.songs, db.scores, db.cacheRecords},
        )
        .watch()
        .asyncMap((_) => _readNotes(songId)),
  );

  @override
  Stream<int> watchConflictCount() => watchForAccount(_session, (account) {
    if (account == null) return Stream.value(0);
    return db
        .customSelect(
          'SELECT COUNT(*) AS conflicts FROM cache_records c '
          'JOIN songs s ON s.id = c.record_id AND s.deleted_at IS NULL '
          'WHERE c.account_id = ? AND c.record_kind = ?',
          variables: [
            Variable.withString(account),
            Variable.withString(CacheKind.scoreConflict),
          ],
          readsFrom: {db.songs, db.cacheRecords},
        )
        .watchSingle()
        .map((row) => row.read<int>('conflicts'));
  });

  @override
  Future<Either<Failure, void>> resolveConflict(
    String songId, {
    required bool keepMine,
    required SongNotes shown,
  }) async {
    try {
      return await db.transaction(() async {
        final id = await db.currentSongId(songId);
        final song = await _songRow(id);
        if (song == null || song.deletedAt != null) {
          return Left(
            BackendErrorCode.versionNotFound.failure(
              message: 'Song with ID "$songId" not found.',
            ),
          );
        }
        if (_isForeign(song)) return Left(_notOwner(id));

        final account = _session?.userId;
        final record = account == null
            ? null
            : await _record(account, CacheKind.scoreConflict, id);
        final row = await _rowOfSong(id);
        // Both copies must be the ones the user looked at.
        if (record == null ||
            _cloudNotes(record).revision != shown.cloud?.revision ||
            row?.id != shown.stored?.score.id ||
            (row == null ? null : _rowToNotes(row).revision) !=
                shown.stored?.revision ||
            (keepMine && row == null)) {
          return Left(BackendErrorCode.notesChanged.failure());
        }
        final cloud = scoreCompanionFromRemote(record);
        final cloudId = cloud.id.value;
        await freeScoreId(db, cloudId, songId: id, keep: row?.id);
        if (keepMine) {
          // Over the cloud row just seen, with an edit later than both.
          final later = SyncPolicy.nextEditMs(row!.editedAtMs);
          await moveScoreRow(
            db,
            row,
            cloudId,
            changes: ScoresCompanion(
              isDirty: const Value(true),
              remoteUpdatedAt: cloud.remoteUpdatedAt,
              editedAtMs: Value(
                later > cloud.editedAtMs.value
                    ? later
                    : cloud.editedAtMs.value + 1,
              ),
            ),
          );
        } else {
          if (row != null) {
            await (db.delete(
              db.scores,
            )..where((t) => t.id.equals(row.id))).go();
          }
          await db.into(db.scores).insertOnConflictUpdate(cloud);
        }
        await (db.delete(db.cacheRecords)..where(
              (t) =>
                  t.accountId.equals(account!) &
                  t.recordKind.equals(CacheKind.scoreConflict) &
                  t.recordId.equals(id),
            ))
            .go();
        return const Right(null);
      });
    } catch (e, st) {
      return Left(
        CacheFailure(
          message: 'Failed to decide the notes of song "$songId": $e',
          stackTrace: st,
        ),
      );
    }
  }

  @override
  Future<Either<Failure, StoredNotes>> saveNotes(
    String songId,
    Score score, {
    required NotesRevision? expected,
    required Map<String, Object?> currentBasis,
    required Map<String, Object?> writtenFor,
  }) async {
    try {
      return await db.transaction(() async {
        final id = await db.currentSongId(songId);
        final song = await _songRow(id);
        if (song == null || song.deletedAt != null) {
          return Left(
            BackendErrorCode.versionNotFound.failure(
              message: 'Song with ID "$songId" not found.',
            ),
          );
        }
        if (_isForeign(song)) return Left(_notOwner(id));

        final row = await _rowOfSong(id);
        final revision = row == null ? null : _revisionOf(row);
        if (revision != expected) {
          return Left(BackendErrorCode.notesChanged.failure());
        }
        if (!sameChordBasis(chordBasisOf(songFromRow(song)), currentBasis)) {
          return Left(BackendErrorCode.chordsChanged.failure());
        }

        var scoreId = row?.id ?? firstNotesId(id);
        var existing = row ?? await _scoreRow(scoreId);
        // Never over the notes of another song.
        if (existing != null && existing.songId != id) {
          scoreId = const Uuid().v4();
          existing = null;
        }
        await _write(
          // The basis alone: no copy of the song's private notes.
          score.copyWith(id: scoreId, metadata: {chordBasisKey: writtenFor}),
          songId: id,
          existing: existing,
        );
        return Right(_rowToNotes((await _scoreRow(scoreId))!));
      });
    } catch (e, st) {
      return Left(
        CacheFailure(
          message: 'Failed to save notes of song "$songId": $e',
          stackTrace: st,
        ),
      );
    }
  }

  @override
  Future<Either<Failure, Song>> saveSongWithNotes(
    String songId, {
    required Score notes,
    required NotesRevision expected,
    required Map<String, Object?> currentBasis,
    required Future<Either<Failure, Song>> Function() saveSong,
  }) async {
    try {
      return await db.transaction(() async {
        final id = await db.currentSongId(songId);
        final song = await _songRow(id);
        if (song == null || song.deletedAt != null) {
          return Left(BackendErrorCode.versionNotFound.failure());
        }
        if (_isForeign(song)) return Left(_notOwner(id));
        final row = await _rowOfSong(id);
        if (row == null || _rowToNotes(row).revision != expected) {
          return Left(BackendErrorCode.notesChanged.failure());
        }
        if (!sameChordBasis(chordBasisOf(songFromRow(song)), currentBasis)) {
          return Left(BackendErrorCode.chordsChanged.failure());
        }
        final saved = await saveSong();
        return saved.fold(Left.new, (value) async {
          final moved = notes.copyWith(
            id: row.id,
            metadata: {chordBasisKey: chordBasisOf(value)},
          );
          // The moved notes under the saved song's own chords, key and
          // spelling: the stored score must not keep the old ones.
          final fitted = fittedScore(value, moved);
          // Thrown, not returned: it takes the song back too.
          if (fitted == null) {
            throw StateError('The moved notes do not fit the song.');
          }
          await _write(
            fitted.copyWith(id: moved.id, metadata: moved.metadata),
            songId: value.id,
            existing: row,
          );
          return Right(value);
        });
      });
    } catch (e, st) {
      return Left(
        CacheFailure(
          message: 'Failed to move the notes of song "$songId": $e',
          stackTrace: st,
        ),
      );
    }
  }

  Future<ScoreEntry?> _scoreRow(String id) =>
      (db.select(db.scores)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// Writes [score] as an unsynced row, keeping what the sync knows of
  /// [existing], the row with its id.
  Future<void> _write(
    Score score, {
    required String? songId,
    required ScoreEntry? existing,
  }) => db
      .into(db.scores)
      .insertOnConflictUpdate(
        ScoresCompanion(
          id: Value(score.id),
          songId: Value(songId),
          title: Value(score.title),
          composer: Value(score.composer),
          artist: Value(score.artist),
          timeSignatureJson: Value(jsonEncode(score.timeSignature.toJson())),
          keySignature: Value(score.keySignature),
          tempo: Value(score.tempo),
          sectionsJson: Value(
            jsonEncode(score.sections.map((s) => s.toJson()).toList()),
          ),
          metadataJson: Value(jsonEncode(score.metadata)),
          updatedAt: Value(DateTime.now()),
          isDirty: const Value(true),
          deletedAt: const Value(null),
          remoteUpdatedAt: Value(existing?.remoteUpdatedAt),
          editedAtMs: Value(SyncPolicy.nextEditMs(existing?.editedAtMs)),
        ),
      );

  @override
  Future<Either<Failure, void>> deleteScore(String id) async {
    try {
      final row =
          await (db.select(db.scores)
                ..where((t) => t.id.equals(id) & t.deletedAt.isNull()))
              .getSingleOrNull();
      if (row == null) {
        return Left(CacheFailure(message: 'Score with ID "$id" not found.'));
      }
      if (await _isForeignVersion(row.songId)) return Left(_notOwner(id));
      if (row.remoteUpdatedAt == null) {
        await (db.delete(db.scores)..where((t) => t.id.equals(id))).go();
      } else {
        await (db.update(db.scores)..where((t) => t.id.equals(id))).write(
          ScoresCompanion(
            deletedAt: Value(DateTime.now()),
            isDirty: const Value(true),
            editedAtMs: Value(SyncPolicy.nextEditMs(row.editedAtMs)),
          ),
        );
      }
      return const Right(null);
    } catch (e, st) {
      return Left(
        CacheFailure(
          message: 'Failed to delete score "$id": $e',
          stackTrace: st,
        ),
      );
    }
  }

  @override
  Stream<Score?> watchScore(String id) {
    return (db.select(db.scores)
          ..where((t) => t.id.equals(id) & t.deletedAt.isNull()))
        .watchSingleOrNull()
        .map((row) => row != null ? _rowToScore(row) : null);
  }

  Score _rowToScore(ScoreEntry row) {
    final sectionsList = (jsonDecode(row.sectionsJson) as List<dynamic>)
        .map((s) => Section.fromJson(s as Map<String, dynamic>))
        .toList();

    final timeSignatureMap =
        jsonDecode(row.timeSignatureJson) as Map<String, dynamic>;

    final metadataMap = jsonDecode(row.metadataJson) as Map<String, dynamic>;

    return Score(
      id: row.id,
      title: row.title,
      composer: row.composer,
      artist: row.artist,
      timeSignature: TimeSignature.fromJson(timeSignatureMap),
      keySignature: row.keySignature,
      tempo: row.tempo,
      sections: sectionsList,
      metadata: metadataMap,
    );
  }
}
