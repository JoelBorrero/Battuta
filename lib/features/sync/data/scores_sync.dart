/// Battuta — Sync of scores (notation) per song version.
///
/// A score belongs to the version named by its local `songId`. Only the owner
/// of a version pushes its scores; deletions are sent as `deleted_at` so other
/// devices learn about them.
///
/// Notes are never overwritten by a sync. A push updates the cloud only where it
/// still is what this device last saw. A pull that finds unsynced notes here and
/// different ones in the cloud keeps both: the cloud copy is stored as a
/// conflict ([CacheKind.scoreConflict]) for the user to decide.
library;

import 'dart:convert';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/sync/data/local_data_claim.dart';
import 'package:battuta/features/sync/data/sync_context.dart';
import 'package:battuta/features/sync/data/sync_mappers.dart';
import 'package:battuta/features/sync/domain/services/sync_policy.dart';
import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import 'package:uuid/uuid.dart';

/// The newest of [rows] (cloud scores of one version) that is not deleted.
Map<String, dynamic>? newestActiveScore(Iterable<Map<String, dynamic>> rows) {
  Map<String, dynamic>? best;
  for (final row in rows) {
    if (row['deleted_at'] != null) continue;
    if (best == null || _stamp(row).compareTo(_stamp(best)) > 0) best = row;
  }
  return best;
}

String _stamp(Map<String, dynamic> row) =>
    SyncPolicy.normalizeTimestamp(row['updated_at']);

/// What the pull does with the local rows of a version that has notes in the
/// cloud.
enum _Pull {
  /// Nothing: in sync, or not this account's to touch.
  none,

  /// There are no local rows: download.
  insert,

  /// Clean rows that are behind: download.
  replace,

  /// Unsynced rows: the same notes, or a conflict.
  unsynced,

  /// Clean rows of a song of mine that was deleted and created again: the same
  /// notes, or a conflict.
  recreated,
}

class ScoresSync {
  ScoresSync(this.ctx);

  final SyncContext ctx;

  AppDatabase get _db => ctx.db;
  String get _me => ctx.accountId;

  // ---- Push ---------------------------------------------------------------

  Future<void> push() async {
    // Scores of versions this account owns and that exist remotely.
    final owned =
        await (_db.select(_db.songs)..where(
              (t) =>
                  t.accountId.equals(_me) &
                  t.ownerId.equals(_me) &
                  t.remoteUpdatedAt.isNotNull() &
                  t.deletedAt.isNull(),
            ))
            .get();
    final ownedIds = {for (final s in owned) s.id};
    if (ownedIds.isEmpty) return;

    // Oldest edit first.
    final rows =
        await (_db.select(_db.scores)
              ..where(
                (t) =>
                    t.songId.isIn(ownedIds) &
                    (t.isDirty.equals(true) | t.remoteUpdatedAt.isNull()),
              )
              ..orderBy([
                (t) => OrderingTerm.asc(t.editedAtMs),
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    for (final row in rows) {
      await ctx.guardRow('score "${row.title}"', () => _pushOne(row.id));
    }
  }

  Future<ScoreEntry?> _row(String id) =>
      (_db.select(_db.scores)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<List<Map<String, dynamic>>> _cloudScores(String versionId) => ctx
      .client
      .from('scores')
      .select('id, updated_at, deleted_at')
      .eq('version_id', versionId);

  Future<void> _pushOne(String id) async {
    ctx.ensureCurrent();
    // Read again: an earlier row of this run may have changed or removed it.
    var row = await _row(id);
    if (row == null || !isUnsyncedScore(row)) return;
    final versionId = row.songId!;

    if (row.deletedAt != null) {
      if (row.remoteUpdatedAt != null && SyncPolicy.isUuid(row.id)) {
        await ctx.client
            .from('scores')
            .update({'deleted_at': DateTime.now().toUtc().toIso8601String()})
            .eq('id', id);
        ctx.pushed++;
      }
      ctx.ensureCurrent();
      await (_db.delete(_db.scores)..where((t) => t.id.equals(id))).go();
      return;
    }

    final cloud = await _cloudScores(versionId);
    final active = newestActiveScore(cloud);
    if (active != null) {
      // Only over what this device last saw. Anything else stays dirty, and
      // the pull records it.
      if (active['id'] == row.id && row.remoteUpdatedAt == _stamp(active)) {
        await _update(row, versionId, _stamp(active));
      }
      return;
    }

    ctx.ensureCurrent();
    final sentId = await migrateScoreId(_db, row.id);
    if (sentId == null) return;
    row = await _row(sentId);
    if (row == null) return;
    final deleted = cloud.where((r) => r['id'] == sentId).firstOrNull;
    if (deleted != null) {
      await _update(row, versionId, _stamp(deleted));
    } else {
      await _insert(row, versionId);
    }
  }

  /// Sends [row] over the cloud row stamped [expected], and no other.
  Future<void> _update(
    ScoreEntry row,
    String versionId,
    String expected,
  ) async {
    final saved = await ctx.client
        .from('scores')
        .update(scorePayload(row, versionId))
        .eq('id', row.id)
        .eq('updated_at', expected)
        .select('updated_at');
    if (saved.isNotEmpty) return _markSent(row, _stamp(saved.first));
    // Zero rows: somebody wrote meanwhile, or row security refused. The second
    // must be reported, or every sync would call itself a success.
    if (!await _versionExists(versionId)) return;
    final now = (await _cloudScores(versionId))
        .where((r) => r['id'] == row.id)
        .firstOrNull;
    if (now == null || _stamp(now) != expected) return;
    ctx.report(
      'score "${row.title}"',
      BackendErrorCode.permissionDenied.failure(
        message: 'The server did not accept the notes.',
      ),
    );
  }

  Future<void> _insert(
    ScoreEntry row,
    String versionId, {
    bool retried = false,
  }) async {
    try {
      final saved = await ctx.client
          .from('scores')
          .insert(scorePayload(row, versionId))
          .select('updated_at')
          .single();
      await _markSent(row, _stamp(saved));
    } on PostgrestException catch (e, st) {
      if (!await _versionExists(versionId)) return;
      final cloud = await _cloudScores(versionId);
      // Somebody else's notes arrived first: the pull records them.
      if (newestActiveScore(cloud) != null) return;
      if (e.code == '23505' &&
          !retried &&
          !cloud.any((r) => r['id'] == row.id)) {
        // The id belongs to something else.
        ctx.ensureCurrent();
        final other = await _rekey(row);
        if (other != null) await _insert(other, versionId, retried: true);
        return;
      }
      ctx.report('score "${row.title}"', e, st);
    }
  }

  /// Gives a never-sent row a random id; null if it changed meanwhile.
  Future<ScoreEntry?> _rekey(ScoreEntry read) => _db.transaction(() async {
    final row = await _row(read.id);
    if (row == null || row.remoteUpdatedAt != null || row.deletedAt != null) {
      return null;
    }
    final id = const Uuid().v4();
    await moveScoreRow(_db, row, id);
    return _row(id);
  });

  Future<bool> _versionExists(String versionId) async =>
      await ctx.client
          .from('song_versions')
          .select('id')
          .eq('id', versionId)
          .maybeSingle() !=
      null;

  /// Notes that [read] reached the cloud as [stamp]. A choice made meanwhile
  /// (the row no longer knows what it knew) stands.
  Future<void> _markSent(ScoreEntry read, String stamp) async {
    ctx.ensureCurrent();
    await _db.transaction(() async {
      Expression<bool> unmoved($ScoresTable t) =>
          t.id.equals(read.id) &
          switch (read.remoteUpdatedAt) {
            final known? => t.remoteUpdatedAt.equals(known),
            null => t.remoteUpdatedAt.isNull(),
          };
      // Edited again while the request ran (its edit time moved on): it stays
      // dirty and goes out on the next sync.
      await (_db.update(_db.scores)
            ..where((t) => unmoved(t) & t.editedAtMs.equals(read.editedAtMs)))
          .write(const ScoresCompanion(isDirty: Value(false)));
      await (_db.update(
        _db.scores,
      )..where(unmoved)).write(ScoresCompanion(remoteUpdatedAt: Value(stamp)));
    });
    ctx.pushed++;
  }

  // ---- Pull ---------------------------------------------------------------

  /// Downloads the scores of every cached version.
  Future<void> pull() async {
    final versions =
        await (_db.select(_db.songs)..where(
              (t) =>
                  t.accountId.equals(_me) &
                  t.deletedAt.isNull() &
                  t.remoteUpdatedAt.isNotNull(),
            ))
            .get();
    final mine = {
      for (final v in versions)
        if (v.ownerId == _me) v.id,
    };
    final versionIds = [for (final v in versions) v.id];

    // The newest active score of each version, and the ids of the scores the
    // backend says were deleted.
    final active = <String, Map<String, dynamic>>{};
    final deletedIds = <String>{};
    for (final chunk in SyncPolicy.chunk(versionIds, SyncContext.idChunkSize)) {
      final rows = await ctx.client
          .from('scores')
          .select('id, version_id, updated_at, deleted_at, created_at')
          .inFilter('version_id', chunk);
      for (final row in rows) {
        final version = row['version_id'] as String;
        if (row['deleted_at'] != null) {
          deletedIds.add(row['id'] as String);
        } else {
          final best = active[version];
          active[version] = newestActiveScore([?best, row])!;
        }
      }
    }

    // Which of them to download.
    final local = await _localScores(versionIds);
    final conflicts = await _records(CacheKind.scoreConflict);
    final wanted = [
      for (final MapEntry(key: version, value: cloud) in active.entries)
        if (_plan(
              local[version] ?? const [],
              cloud,
              mine: mine.contains(version),
              conflict: conflicts[version],
            ) !=
            _Pull.none)
          cloud['id'] as String,
    ];
    for (final chunk in SyncPolicy.chunk(wanted, SyncContext.rowChunkSize)) {
      final rows = await ctx.client
          .from('scores')
          .select()
          .inFilter('id', chunk);
      ctx.ensureCurrent();
      await _db.transaction(() async {
        for (final row in rows) {
          if (row['deleted_at'] == null) await _apply(row);
        }
      });
    }

    await _settle(versionIds, mine, active, deletedIds);
  }

  Future<Map<String, List<ScoreEntry>>> _localScores(List<String> ids) async {
    final rows = await (_db.select(
      _db.scores,
    )..where((t) => t.songId.isIn(ids))).get();
    final byVersion = <String, List<ScoreEntry>>{};
    for (final row in rows) {
      byVersion.putIfAbsent(row.songId!, () => []).add(row);
    }
    return byVersion;
  }

  /// The account's cache records of [kind], by record id.
  Future<Map<String, Map<String, dynamic>>> _records(String kind) async {
    final rows = await (_db.select(
      _db.cacheRecords,
    )..where((t) => t.accountId.equals(_me) & t.recordKind.equals(kind))).get();
    return {
      for (final row in rows)
        row.recordId: jsonDecode(row.json) as Map<String, dynamic>,
    };
  }

  Future<void> _record(String kind, String id, Map<String, dynamic> json) => _db
      .into(_db.cacheRecords)
      .insertOnConflictUpdate(
        CacheRecordsCompanion.insert(
          accountId: _me,
          recordKind: kind,
          recordId: id,
          json: jsonEncode(json),
        ),
      );

  /// The rule for the [rows] of one version, whose newest active cloud score is
  /// [cloud]. The first that applies wins; rows are taken by version, never by
  /// score id.
  _Pull _plan(
    List<ScoreEntry> rows,
    Map<String, dynamic> cloud, {
    required bool mine,
    required Map<String, dynamic>? conflict,
  }) {
    // A pending deletion goes out first.
    if (rows.any((r) => r.deletedAt != null)) return _Pull.none;
    final id = cloud['id'] as String;
    final stamp = _stamp(cloud);
    final unsynced = rows.where(isUnsyncedScore);
    if (unsynced.isNotEmpty) {
      // Of another account on this device: not ours to compare.
      if (!mine) return _Pull.none;
      // Edited on top of what the cloud has: its push is pending.
      if (unsynced.any((r) => r.id == id && r.remoteUpdatedAt == stamp)) {
        return _Pull.none;
      }
      // Already recorded.
      if (conflict != null &&
          conflict['id'] == id &&
          _stamp(conflict) == stamp) {
        return _Pull.none;
      }
      return _Pull.unsynced;
    }
    if (rows.isEmpty) return _Pull.insert;
    final current = rows.where((r) => r.id == id).firstOrNull;
    if (current?.remoteUpdatedAt == stamp) return _Pull.none;
    if (!mine) return _Pull.replace;
    if (current != null && !_createdAfter(cloud, current.remoteUpdatedAt!)) {
      return _Pull.replace;
    }
    return _Pull.recreated;
  }

  /// Whether [cloud] was created after the stamp this device last synced: then
  /// it is not the row the device knew, even with the same id. Both times are
  /// the server's.
  bool _createdAfter(Map<String, dynamic> cloud, String known) {
    final created = DateTime.tryParse('${cloud['created_at']}');
    return created != null && created.isAfter(DateTime.parse(known));
  }

  /// Applies a downloaded cloud score, deciding again on the rows as they are
  /// now. Runs in the caller's transaction.
  Future<void> _apply(Map<String, dynamic> cloud) async {
    final version = cloud['version_id'] as String;
    final song = await (_db.select(
      _db.songs,
    )..where((t) => t.id.equals(version))).getSingleOrNull();
    if (song == null || song.accountId != _me || song.deletedAt != null) return;
    final rows = (await _localScores([version]))[version] ?? const [];
    final plan = _plan(
      rows,
      cloud,
      mine: song.ownerId == _me,
      conflict: (await _records(CacheKind.scoreConflict))[version],
    );
    final remote = scoreCompanionFromRemote(cloud);
    final id = cloud['id'] as String;
    switch (plan) {
      case _Pull.none:
        return;
      case _Pull.insert || _Pull.replace:
        await (_db.delete(
          _db.scores,
        )..where((t) => t.songId.equals(version) & t.id.equals(id).not())).go();
        await freeScoreId(_db, id, songId: version, keep: _ownRow(rows, id));
        await _db.into(_db.scores).insertOnConflictUpdate(remote);
        ctx.pulled++;
      case _Pull.unsynced || _Pull.recreated:
        final candidates = [
          for (final row in rows)
            if (plan == _Pull.recreated || isUnsyncedScore(row)) row,
        ]..sort((a, b) => b.editedAtMs.compareTo(a.editedAtMs));
        final match = candidates
            .where(
              (r) => sameNotes(
                sectionsJson: r.sectionsJson,
                metadataJson: r.metadataJson,
                otherSectionsJson: remote.sectionsJson.value,
                otherMetadataJson: remote.metadataJson.value,
              ),
            )
            .firstOrNull;
        if (match != null) {
          await _adopt(match, id, _stamp(cloud), version);
          if (plan == _Pull.recreated) {
            await (_db.delete(_db.scores)..where(
                  (t) =>
                      t.songId.equals(version) &
                      t.id.equals(id).not() &
                      t.isDirty.equals(false) &
                      t.remoteUpdatedAt.isNotNull(),
                ))
                .go();
          }
        } else {
          if (plan == _Pull.recreated) {
            await (_db.update(_db.scores)
                  ..where((t) => t.songId.equals(version)))
                .write(const ScoresCompanion(isDirty: Value(true)));
          }
          await _record(CacheKind.scoreConflict, version, cloud);
        }
        ctx.pulled++;
    }
  }

  String? _ownRow(List<ScoreEntry> rows, String id) =>
      rows.any((r) => r.id == id) ? id : null;

  /// The cloud already has the notes of [row] (a push whose answer was lost, or
  /// the same notes sent from elsewhere): takes its id and stamp.
  Future<void> _adopt(
    ScoreEntry row,
    String id,
    String stamp,
    String version,
  ) async {
    await freeScoreId(_db, id, songId: version, keep: row.id);
    await moveScoreRow(
      _db,
      row,
      id,
      changes: ScoresCompanion(
        isDirty: const Value(false),
        remoteUpdatedAt: Value(stamp),
      ),
    );
  }

  /// Once every version with notes went through the rules: drops the conflicts
  /// that ended, notes which songs were looked at, and deals with the clean
  /// rows the cloud no longer has.
  Future<void> _settle(
    List<String> versionIds,
    Set<String> mine,
    Map<String, Map<String, dynamic>> active,
    Set<String> deletedIds,
  ) async {
    bool clean(ScoreEntry row) =>
        row.deletedAt == null && !isUnsyncedScore(row);

    /// Gone from the cloud without anybody deleting it.
    bool absent(ScoreEntry row) =>
        clean(row) &&
        !active.containsKey(row.songId) &&
        !deletedIds.contains(row.id);

    final local = await _localScores(versionIds);
    final rows = local.values.expand((r) => r).toList();
    final checked = await _records(CacheKind.scoresChecked);
    final unchecked = [
      for (final version in versionIds)
        // Another account's unsynced notes: nothing is recorded.
        if (!checked.containsKey(version) &&
            (mine.contains(version) ||
                !(local[version] ?? const []).any(isUnsyncedScore)))
          version,
    ];
    final stale = rows.any(
      (r) =>
          clean(r) &&
          (deletedIds.contains(r.id) ||
              (active[r.songId] != null && active[r.songId]!['id'] != r.id) ||
              absent(r)),
    );
    // A version of mine that still exists but lost its notes: nobody deleted
    // them, so they are sent again.
    final lost = {
      for (final row in rows)
        if (absent(row) && mine.contains(row.songId)) row.songId!,
    };
    final present = <String>{};
    for (final chunk in SyncPolicy.chunk(
      lost.toList(),
      SyncContext.idChunkSize,
    )) {
      final found = await ctx.client
          .from('song_versions')
          .select('id')
          .inFilter('id', chunk);
      present.addAll([for (final v in found) v['id'] as String]);
    }
    // A deactivated account is shown lists with rows hidden. (What it wrongly
    // notes as checked goes away with the sign-out.)
    if (stale) await ctx.ensureAccount();
    ctx.ensureCurrent();

    await _db.transaction(() async {
      final now = await _localScores(versionIds);
      for (final row in now.values.expand((r) => r)) {
        if (!clean(row)) continue;
        final cloud = active[row.songId];
        if (absent(row) && mine.contains(row.songId)) {
          if (!present.contains(row.songId)) continue;
          await (_db.update(
            _db.scores,
          )..where((t) => t.id.equals(row.id))).write(
            const ScoresCompanion(
              isDirty: Value(true),
              remoteUpdatedAt: Value(null),
            ),
          );
        } else if (deletedIds.contains(row.id) ||
            absent(row) ||
            // A leftover beside the cloud's row; never the only one here.
            (cloud != null &&
                cloud['id'] != row.id &&
                now[row.songId]!.any((r) => r.id == cloud['id']))) {
          await (_db.delete(
            _db.scores,
          )..where((t) => t.id.equals(row.id))).go();
          ctx.pulled++;
        }
      }
      for (final version in (await _records(CacheKind.scoreConflict)).keys) {
        final rows = now[version];
        if (rows != null && !rows.any(isUnsyncedScore)) {
          await (_db.delete(_db.cacheRecords)..where(
                (t) =>
                    t.accountId.equals(_me) &
                    t.recordKind.equals(CacheKind.scoreConflict) &
                    t.recordId.equals(version),
              ))
              .go();
        }
      }
      for (final version in unchecked) {
        await _record(CacheKind.scoresChecked, version, const {});
      }
    });
  }
}
