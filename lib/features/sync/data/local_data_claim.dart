/// Battuta — First sign-in: claiming local-mode data and giving legacy rows
/// backend-compatible ids.
///
/// Both operate on the local Drift database only, so they are unit tested
/// without a backend.
library;

import 'dart:convert';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/score/data/repositories/drift_score_repository.dart';
import 'package:battuta/features/sync/domain/services/sync_policy.dart';
import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

/// How many local-mode rows an account claimed.
class ClaimResult {
  const ClaimResult({this.songs = 0, this.setlists = 0});

  final int songs;
  final int setlists;
}

/// Assigns the local-mode rows (`accountId == null`) to [accountId].
///
/// Songs become the account's **private** versions labelled "Original" and are
/// marked for upload; setlists become personal setlists. Bundled sample data
/// (`seed-*`) is never claimed, and rows another account already claimed are
/// not touched.
Future<ClaimResult> claimLocalData(AppDatabase db, String accountId) {
  return db.transaction(() async {
    final songRows =
        await (db.select(db.songs)..where(
              (t) =>
                  t.accountId.isNull() &
                  t.ownerId.isNull() &
                  t.deletedAt.isNull(),
            ))
            .get();
    var songs = 0;
    for (final row in songRows) {
      if (!SyncPolicy.isClaimable(row.id)) continue;
      await (db.update(db.songs)..where((t) => t.id.equals(row.id))).write(
        SongsCompanion(
          accountId: Value(accountId),
          ownerId: Value(accountId),
          label: const Value('Original'),
          visibility: const Value('private'),
          sharedOrganizationIdsJson: const Value('[]'),
          isDirty: const Value(true),
          editedAtMs: Value(SyncPolicy.nextEditMs(row.editedAtMs)),
        ),
      );
      songs++;
    }

    final setlistRows = await (db.select(
      db.setlists,
    )..where((t) => t.accountId.isNull() & t.deletedAt.isNull())).get();
    var setlists = 0;
    for (final row in setlistRows) {
      if (!SyncPolicy.isClaimable(row.id)) continue;
      await (db.update(db.setlists)..where((t) => t.id.equals(row.id))).write(
        SetlistsCompanion(
          accountId: Value(accountId),
          organizationId: const Value(null),
          isDirty: const Value(true),
          editedAtMs: Value(SyncPolicy.nextEditMs(row.editedAtMs)),
        ),
      );
      setlists++;
    }
    return ClaimResult(songs: songs, setlists: setlists);
  });
}

/// Replaces the non-UUID ids of the account's songs that never reached the
/// backend (`song_1700000000000`) with UUIDs, and follows the change in the
/// scores and setlist entries that point to them.
///
/// Returns how many songs were renamed, and notes each one in
/// [AppDatabase.renamedSongIds].
Future<int> migrateLegacySongIds(
  AppDatabase db,
  String accountId, {
  Uuid uuid = const Uuid(),
}) async {
  final renames = <String, String>{};
  Future<int> rename() async {
    final rows =
        await (db.select(db.songs)..where(
              (t) =>
                  t.accountId.equals(accountId) &
                  t.ownerId.equals(accountId) &
                  t.remoteUpdatedAt.isNull(),
            ))
            .get();
    renames.addAll({
      for (final row in rows)
        if (!SyncPolicy.isUuid(row.id) && SyncPolicy.isClaimable(row.id))
          row.id: uuid.v4(),
    });
    if (renames.isEmpty) return 0;

    for (final row in rows.where((r) => renames.containsKey(r.id))) {
      final newId = renames[row.id]!;
      await db
          .into(db.songs)
          .insert(row.toCompanion(true).copyWith(id: Value(newId)));
      await (db.delete(db.songs)..where((t) => t.id.equals(row.id))).go();
      await (db.update(db.scores)..where((t) => t.songId.equals(row.id))).write(
        ScoresCompanion(songId: Value(newId), isDirty: const Value(true)),
      );
    }

    // Setlist entries keep pointing to the renamed songs.
    final setlistRows = await db.select(db.setlists).get();
    for (final setlist in setlistRows) {
      if (!renames.keys.any(setlist.itemsJson.contains)) continue;
      final items = (jsonDecode(setlist.itemsJson) as List<dynamic>)
          .cast<Map<String, dynamic>>();
      var changed = false;
      for (final item in items) {
        final target = renames[item['songId']];
        if (target != null) {
          item['songId'] = target;
          changed = true;
        }
      }
      if (!changed) continue;
      await (db.update(
        db.setlists,
      )..where((t) => t.id.equals(setlist.id))).write(
        SetlistsCompanion(
          itemsJson: Value(jsonEncode(items)),
          isDirty: Value(setlist.accountId == accountId),
          editedAtMs: Value(SyncPolicy.nextEditMs(setlist.editedAtMs)),
        ),
      );
    }
    // Filled before the commit: whatever waited for this transaction may run
    // before the code after it.
    db.renamedSongIds.addAll(renames);
    return renames.length;
  }

  try {
    return await db.transaction(rename);
  } catch (_) {
    renames.keys.forEach(db.renamedSongIds.remove);
    rethrow;
  }
}

/// A setlist ready to be pushed: UUID ids for the setlist (only while it never
/// reached the backend) and for every entry.
class SetlistIdMigration {
  const SetlistIdMigration({required this.id, required this.itemsJson});

  final String id;
  final String itemsJson;
}

/// Gives the setlist [row] backend-compatible ids, updating the local row.
/// Returns the (possibly new) id and entries JSON.
Future<SetlistIdMigration> migrateSetlistIds(
  AppDatabase db,
  SetlistEntry row, {
  Uuid uuid = const Uuid(),
}) async {
  final items = (jsonDecode(row.itemsJson) as List<dynamic>)
      .cast<Map<String, dynamic>>();
  var itemsChanged = false;
  for (final item in items) {
    final id = item['id'] as String?;
    if (id == null || !SyncPolicy.isUuid(id)) {
      item['id'] = uuid.v4();
      itemsChanged = true;
    }
  }
  final renameSetlist =
      row.remoteUpdatedAt == null && !SyncPolicy.isUuid(row.id);
  if (!itemsChanged && !renameSetlist) {
    return SetlistIdMigration(id: row.id, itemsJson: row.itemsJson);
  }
  final newJson = jsonEncode(items);
  final newId = renameSetlist ? uuid.v4() : row.id;
  await db.transaction(() async {
    if (renameSetlist) {
      await db
          .into(db.setlists)
          .insert(
            row
                .toCompanion(true)
                .copyWith(id: Value(newId), itemsJson: Value(newJson)),
          );
      await (db.delete(db.setlists)..where((t) => t.id.equals(row.id))).go();
    } else {
      await (db.update(db.setlists)..where((t) => t.id.equals(row.id))).write(
        SetlistsCompanion(itemsJson: Value(newJson)),
      );
    }
  });
  return SetlistIdMigration(id: newId, itemsJson: newJson);
}

/// Whether the cloud does not have what this row holds: it has unsynced edits,
/// or it never reached the backend.
bool isUnsyncedScore(ScoreEntry row) =>
    row.isDirty || row.remoteUpdatedAt == null;

/// Whether two stored scores hold the same notes, written for the same chords:
/// the events of each measure and the chord basis. Everything else in a score
/// comes from the song.
bool sameNotes({
  required String sectionsJson,
  required String metadataJson,
  required String otherSectionsJson,
  required String otherMetadataJson,
}) {
  Object notes(String sections, String metadata) => [
    (jsonDecode(metadata) as Map)[chordBasisKey],
    [
      // Written by any client: a part that is missing reads as empty, never
      // as an error that would stop every sync.
      for (final section in jsonDecode(sections) as List<dynamic>)
        [
          for (final measure
              in (section as Map)['measures'] as List<dynamic>? ?? const [])
            (measure as Map)['events'],
        ],
    ],
  ];
  return const DeepCollectionEquality().equals(
    notes(sectionsJson, metadataJson),
    notes(otherSectionsJson, otherMetadataJson),
  );
}

/// Stores [row] under [id], with [changes] (what they leave out stays as it
/// is). Call it in a transaction, with [id] free or [row]'s own.
Future<void> moveScoreRow(
  AppDatabase db,
  ScoreEntry row,
  String id, {
  ScoresCompanion changes = const ScoresCompanion(),
}) async {
  Value<T>? given<T>(Value<T> value) => value.present ? value : null;
  await (db.delete(db.scores)..where((t) => t.id.equals(row.id))).go();
  await db
      .into(db.scores)
      .insert(
        row
            .toCompanion(false)
            .copyWith(
              id: Value(id),
              isDirty: given(changes.isDirty),
              remoteUpdatedAt: given(changes.remoteUpdatedAt),
              editedAtMs: given(changes.editedAtMs),
            ),
      );
}

/// Makes [id] free for the notes of the song [songId], in the caller's
/// transaction: a clean row of that song holding it is deleted (the cloud has
/// it), an unsynced one gets a new id and counts as never sent. [keep] is the
/// row that is about to take the id.
Future<void> freeScoreId(
  AppDatabase db,
  String id, {
  required String songId,
  String? keep,
  Uuid uuid = const Uuid(),
}) async {
  if (id == keep) return;
  final other = await (db.select(
    db.scores,
  )..where((t) => t.id.equals(id))).getSingleOrNull();
  if (other == null) return;
  if (other.songId == songId && !isUnsyncedScore(other)) {
    await (db.delete(db.scores)..where((t) => t.id.equals(id))).go();
    return;
  }
  await moveScoreRow(
    db,
    other,
    uuid.v4(),
    changes: const ScoresCompanion(
      isDirty: Value(true),
      remoteUpdatedAt: Value(null),
    ),
  );
}

/// Gets the score [id], about to be inserted into a cloud that has no notes for
/// its version, the id it goes up with. One that never reached the backend
/// takes the first-notes id of its version, so that two devices sending first
/// notes collide instead of leaving two.
///
/// Returns null when this row is not to be sent: it is gone or a tombstone; or
/// another row of the song has that id, and then it is deleted if both hold the
/// same notes and otherwise stays unsynced, for the user to choose.
Future<String?> migrateScoreId(
  AppDatabase db,
  String id, {
  Uuid uuid = const Uuid(),
}) => db.transaction(() async {
  Future<ScoreEntry?> stored(String id) =>
      (db.select(db.scores)..where((t) => t.id.equals(id))).getSingleOrNull();

  final row = await stored(id);
  final songId = row?.songId;
  if (row == null || songId == null || row.deletedAt != null) return null;
  if (row.remoteUpdatedAt != null) return row.id;

  var target = firstNotesId(songId);
  if (row.id == target && SyncPolicy.isUuid(target)) return target;
  final other = await stored(target);
  if (other != null && other.songId == songId) {
    if (other.deletedAt == null &&
        sameNotes(
          sectionsJson: row.sectionsJson,
          metadataJson: row.metadataJson,
          otherSectionsJson: other.sectionsJson,
          otherMetadataJson: other.metadataJson,
        )) {
      await (db.delete(db.scores)..where((t) => t.id.equals(row.id))).go();
    }
    return null;
  }
  // The id belongs to something else.
  if (other != null || !SyncPolicy.isUuid(target)) {
    if (SyncPolicy.isUuid(row.id)) return row.id;
    target = uuid.v4();
  }
  await moveScoreRow(db, row, target);
  return target;
});
