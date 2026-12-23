/// Battuta — Sync of song versions (`songs` + `song_versions` + shares).
///
/// A local [SongEntry] is one backend version. Push sends the account's own
/// dirty versions; pull downloads the versions the account can read and keeps
/// offline: its own, those in the repertoire of its organizations and those
/// its setlists point to. Everything else the backend shows (other users'
/// public versions) is fetched online only.
library;

import 'dart:convert';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/features/organizations/data/organizations_local_cache.dart';
import 'package:battuta/features/repertoire/data/repositories/setlist_row_mapper.dart';
import 'package:battuta/features/repertoire/data/repositories/song_row_mapper.dart';
import 'package:battuta/features/sync/data/local_data_claim.dart';
import 'package:battuta/features/sync/data/sync_context.dart';
import 'package:battuta/features/sync/data/sync_mappers.dart';
import 'package:battuta/features/sync/domain/services/sync_policy.dart';
import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

/// Whether the backend refused a share for good (row-level security or a
/// constraint), as opposed to a transient failure worth retrying.
bool isRefusedShare(PostgrestException e) {
  final code = e.code ?? '';
  return code == '42501' || code.startsWith('23');
}

/// The stamp of a handed-back row. It matches nothing in the cloud, so the
/// pull downloads the version again.
final _staleStamp = SyncPolicy.normalizeTimestamp(null);

/// What a pull saw in the cloud, for the setlists.
class CloudLinks {
  const CloudLinks({
    required this.shown,
    required this.repertoire,
    required this.links,
  });

  /// The versions the backend showed this account.
  final Set<String> shown;

  /// `(organization, version)` of the repertoires of this account.
  final Set<(String, String)> repertoire;

  /// The version each linked setlist entry has, by entry id.
  final Map<String, String> links;

  /// Whether an entry of a setlist of [organizationId] (null: personal) can
  /// link to [versionId].
  bool holdable(String versionId, String? organizationId) =>
      organizationId == null
      ? shown.contains(versionId)
      : repertoire.contains((organizationId, versionId));
}

class VersionsSync {
  VersionsSync(this.ctx);

  final SyncContext ctx;

  AppDatabase get _db => ctx.db;
  String get _me => ctx.accountId;

  // ---- Push ---------------------------------------------------------------

  Future<void> push() async {
    final rows =
        await (_db.select(_db.songs)..where(
              (t) =>
                  t.accountId.equals(_me) &
                  t.ownerId.equals(_me) &
                  t.isDirty.equals(true),
            ))
            .get();
    // A fork is pushed after the version it was made from (its lineage must
    // point at a version that already exists).
    final pending = {for (final row in rows) row.id};
    final ordered = <SongEntry>[];
    var waiting = rows;
    while (waiting.isNotEmpty) {
      final ready = [
        for (final row in waiting)
          if (!pending.contains(row.forkedFromVersionId)) row,
      ];
      // A cycle cannot happen; if it ever does, push the rest as they are.
      final batch = ready.isEmpty ? waiting : ready;
      ordered.addAll(batch);
      pending.removeAll(batch.map((r) => r.id));
      waiting = [
        for (final row in waiting)
          if (!batch.contains(row)) row,
      ];
    }
    for (final row in ordered) {
      if (SyncPolicy.isLocalOnly(row.id) || !SyncPolicy.isUuid(row.id)) {
        continue;
      }
      await ctx.guardRow('song "${row.title}"', () => _pushOne(row));
    }
  }

  Future<void> _pushOne(SongEntry row) async {
    final remote = await ctx.client
        .from('song_versions')
        .select('id, updated_at, edited_at, song_id')
        .eq('id', row.id)
        .maybeSingle();
    final remoteStamp = remote == null
        ? null
        : SyncPolicy.normalizeTimestamp(remote['updated_at']);

    if (row.deletedAt != null) {
      await _pushDelete(row, remote, remoteStamp);
      return;
    }

    String? stamp;
    var workId = row.songWorkId ?? remote?['song_id'] as String?;
    if (remote != null) {
      // Moving the version to another song is its own decision, like a
      // sharing change: it goes out whichever side wins the content.
      if (row.moveDirty && row.songWorkId != null) {
        workId = await _pushMove(row);
      }
      final decision = SyncPolicy.decidePush(
        localEditedMs: row.editedAtMs,
        knownRemoteUpdatedAt: row.remoteUpdatedAt,
        remoteUpdatedAt: remoteStamp!,
        remoteEditedMs: SyncPolicy.timestampMs(
          remote['edited_at'] ?? remote['updated_at'],
        ),
      );
      if (decision == PushDecision.remoteWins) {
        // Another device edited it later: drop this edit, the pull applies it.
        // A sharing change is a separate decision and still goes out.
        if (row.sharingDirty) {
          await _pushSharing(row);
        }
      } else {
        await _renameWork(workId ?? remote['song_id'] as String, row);
        final saved = await ctx.client
            .from('song_versions')
            .update(versionUpdatePayload(row, withSharing: row.sharingDirty))
            .eq('id', row.id)
            .select('updated_at, song_id');
        if (row.sharingDirty) await _pushShares(row);
        // The stamp of this write, never of a later read: another device may
        // write right after it. Zero rows: the version is gone (the read
        // throws and the edit stays) or the server refused the write.
        final updated =
            saved.firstOrNull ??
            await ctx.client
                .from('song_versions')
                .select('updated_at, song_id')
                .eq('id', row.id)
                .single();
        stamp = SyncPolicy.normalizeTimestamp(updated['updated_at']);
        workId = updated['song_id'] as String?;
      }
    } else {
      // A pending edit on a version the backend no longer has (the owner
      // deleted it on another device) creates it again: the edit is kept.
      // The song is the one the version was linked to, or the one with this
      // title and artist (the backend joins exact duplicates).
      // Its notes went with it: they are sent again. Marked before the insert,
      // so they still are if the app dies right after it.
      ctx.ensureCurrent();
      await (_db.update(
        _db.scores,
      )..where((t) => t.songId.equals(row.id) & t.deletedAt.isNull())).write(
        const ScoresCompanion(
          isDirty: Value(true),
          remoteUpdatedAt: Value(null),
        ),
      );
      final songId = await _songForNewVersion(row);
      // A fork made offline whose parent is no longer visible (it went
      // private, or was deleted) keeps its content but loses the lineage: the
      // backend refuses lineage from a version the owner cannot see.
      var keepLineage = row.forkedFromVersionId != null;
      if (keepLineage) {
        final parent = await ctx.client
            .from('song_versions')
            .select('id')
            .eq('id', row.forkedFromVersionId!)
            .maybeSingle();
        keepLineage = parent != null;
      }
      // No `returning`: the select policy of a version cannot see the row
      // inside the statement that creates it.
      await ctx.client
          .from('song_versions')
          .insert(
            versionInsertPayload(
              row,
              workId: songId,
              ownerId: _me,
              keepLineage: keepLineage,
            ),
          );
      await _pushShares(row);
      final inserted = await ctx.client
          .from('song_versions')
          .select('updated_at, song_id')
          .eq('id', row.id)
          .single();
      stamp = SyncPolicy.normalizeTimestamp(inserted['updated_at']);
      workId = inserted['song_id'] as String?;
    }

    ctx.ensureCurrent();
    await _db.transaction(() async {
      if (row.sharingDirty) await _clearSharingDirty(row);
      // The song the backend put the version under becomes the local one,
      // unless the user moved it again while the request was in flight (that
      // newer move stays queued).
      Future<int> unmoved(SongsCompanion changes) =>
          (_db.update(_db.songs)..where(
                (t) =>
                    t.id.equals(row.id) &
                    (row.songWorkId == null
                        ? t.songWorkId.isNull()
                        : t.songWorkId.equals(row.songWorkId!)),
              ))
              .write(changes);
      if (workId != null) {
        await unmoved(
          SongsCompanion(
            songWorkId: Value(workId),
            moveDirty: const Value(false),
          ),
        );
      } else if (row.moveDirty) {
        await unmoved(const SongsCompanion(moveDirty: Value(false)));
      }
      // A stale stamp stays, so that the pull of this run brings what the copy
      // did not know: the sharing.
      if (stamp != null && row.remoteUpdatedAt != _staleStamp) {
        await (_db.update(_db.songs)..where((t) => t.id.equals(row.id))).write(
          SongsCompanion(remoteUpdatedAt: Value(stamp)),
        );
      }
      // The user may have edited the song while the request was in flight (its
      // edit time moved on): then it stays dirty and goes out on the next sync.
      await (_db.update(_db.songs)..where(
            (t) =>
                t.id.equals(row.id) &
                t.editedAtMs.equals(row.editedAtMs) &
                t.sharingDirty.equals(false) &
                // Deleted meanwhile: the deletion is still to be sent.
                t.deletedAt.isNull(),
          ))
          .write(const SongsCompanion(isDirty: Value(false)));
      if (remote == null) {
        // Setlists that pointed to this song before it existed remotely must
        // be pushed again so their entries link to the version.
        await (_db.update(_db.setlists)..where(
              (t) =>
                  t.accountId.equals(_me) &
                  t.itemsJson.like('%"songId":"${row.id}"%'),
            ))
            .write(const SetlistsCompanion(isDirty: Value(true)));
      }
    });
    ctx.pushed++;
  }

  /// Pushes label and visibility on their own (the content lost its conflict),
  /// then the shares.
  Future<void> _pushSharing(SongEntry row) async {
    await ctx.client
        .from('song_versions')
        .update(versionSharingPayload(row))
        .eq('id', row.id);
    await _pushShares(row);
  }

  /// Applies the difference between the shares of [row] and the backend's.
  ///
  /// A share the backend refuses (an organization the owner is not a member
  /// of, say) is reported once; the local copy then takes the backend's state
  /// so the change is not retried on every sync. Each organization is added on
  /// its own, so one refused share never drops the others. Any other error
  /// (network, timeout) propagates: the row stays dirty and is retried later
  /// instead of silently reverting the user's change.
  Future<void> _pushShares(SongEntry row) async {
    final wanted = row.visibility == 'organizations'
        ? decodeStringList(row.sharedOrganizationIdsJson).toSet()
        : <String>{};
    final current = {
      for (final r
          in await ctx.client
              .from('version_shares')
              .select('organization_id')
              .eq('version_id', row.id))
        r['organization_id'] as String,
    };
    final remove = current.difference(wanted);
    if (remove.isNotEmpty) {
      await ctx.client
          .from('version_shares')
          .delete()
          .eq('version_id', row.id)
          .inFilter('organization_id', remove.toList());
    }
    var refused = false;
    for (final org in wanted.difference(current)) {
      try {
        await ctx.client.from('version_shares').insert({
          'version_id': row.id,
          'organization_id': org,
        });
      } on PostgrestException catch (e, st) {
        if (!isRefusedShare(e)) rethrow;
        ctx.report('sharing of "${row.title}"', e, st);
        refused = true;
      }
    }
    if (refused) await _adoptRemoteSharing(row);
  }

  /// Replaces the local label, visibility and shares with the backend's, unless
  /// they changed again while the push was running.
  Future<void> _adoptRemoteSharing(SongEntry row) async {
    final remote = await ctx.client
        .from('song_versions')
        .select('label, visibility, version_shares(organization_id)')
        .eq('id', row.id)
        .maybeSingle();
    if (remote == null) return;
    // A refused share may mean the account was deactivated, and then the
    // backend shows none of them.
    await ctx.ensureAccount();
    ctx.ensureCurrent();
    await (_db.update(
      _db.songs,
    )..where((t) => _sharingUnchanged(t, row))).write(
      SongsCompanion(
        label: Value(remote['label'] as String? ?? row.label),
        visibility: Value(remote['visibility'] as String? ?? row.visibility),
        sharedOrganizationIdsJson: Value(
          jsonEncode([
            for (final s in (remote['version_shares'] as List?) ?? const [])
              (s as Map)['organization_id'] as String,
          ]),
        ),
        sharingDirty: const Value(false),
      ),
    );
  }

  /// Clears the sharing flag unless label, visibility or shares changed again
  /// while the push was running.
  Future<void> _clearSharingDirty(SongEntry row) async {
    await (_db.update(_db.songs)..where((t) => _sharingUnchanged(t, row)))
        .write(const SongsCompanion(sharingDirty: Value(false)));
  }

  /// The local row of [row], while its sharing is still the one that was sent.
  Expression<bool> _sharingUnchanged($SongsTable t, SongEntry row) =>
      t.id.equals(row.id) &
      t.label.equals(row.label) &
      t.visibility.equals(row.visibility) &
      t.sharedOrganizationIdsJson.equals(row.sharedOrganizationIdsJson);

  /// The song a version that does not exist on the backend yet goes under:
  /// the one it was linked to when that still exists, otherwise the song with
  /// its title and artist (created if missing). Songs are never created with a
  /// client-made id, so two devices typing the same song land on one song.
  Future<String> _songForNewVersion(SongEntry row) async {
    final linked = row.songWorkId;
    if (linked != null) {
      final work = await ctx.client
          .from('songs')
          .select('id')
          .eq('id', linked)
          .maybeSingle();
      if (work != null) return linked;
    }
    return _findOrCreateSong(row);
  }

  Future<String> _findOrCreateSong(SongEntry row) async {
    final id = await ctx.client.rpc(
      'find_or_create_song',
      params: {'p_title': row.title, 'p_artist': row.artist},
    );
    return id as String;
  }

  /// Applies a queued "move to another song" and returns the song the version
  /// is under now. A target that no longer exists is replaced by the song with
  /// the title and artist the version shows.
  Future<String> _pushMove(SongEntry row) async {
    Future<void> move(String songId) => ctx.client.rpc(
      'move_version_to_song',
      params: {'p_version_id': row.id, 'p_song_id': songId},
    );
    final target = row.songWorkId!;
    try {
      await move(target);
      return target;
    } on PostgrestException catch (e) {
      if (!e.message.contains('song_not_found')) rethrow;
      final replacement = await _findOrCreateSong(row);
      await move(replacement);
      return replacement;
    }
  }

  /// The creator of a song keeps its title and artist in step with the
  /// version they edit. A name another song already has is refused by the
  /// backend (`song_exists`): the local copy then takes the song's real name
  /// instead of retrying on every sync.
  Future<void> _renameWork(String workId, SongEntry row) async {
    final work = await ctx.client
        .from('songs')
        .select('id, created_by, title, artist')
        .eq('id', workId)
        .maybeSingle();
    if (work == null ||
        work['created_by'] != _me ||
        (work['title'] == row.title && work['artist'] == row.artist)) {
      return;
    }
    try {
      await ctx.client
          .from('songs')
          .update({'title': row.title, 'artist': row.artist})
          .eq('id', workId);
    } on PostgrestException catch (e, st) {
      if (!e.message.contains('song_exists')) rethrow;
      ctx.report('renaming "${row.title}"', e, st);
      ctx.ensureCurrent();
      await (_db.update(_db.songs)..where((t) => t.id.equals(row.id))).write(
        SongsCompanion(
          title: Value(work['title'] as String),
          artist: Value(work['artist'] as String? ?? ''),
        ),
      );
    }
  }

  Future<void> _pushDelete(
    SongEntry row,
    Map<String, dynamic>? remote,
    String? remoteStamp,
  ) async {
    final deletedAtMs = row.deletedAt!.millisecondsSinceEpoch;
    var keep = false;
    if (remoteStamp != null) {
      keep =
          SyncPolicy.decideDelete(
                deletedAtMs: deletedAtMs,
                knownRemoteUpdatedAt: row.remoteUpdatedAt,
                remoteUpdatedAt: remoteStamp,
                remoteEditedMs: SyncPolicy.timestampMs(
                  remote!['edited_at'] ?? remote['updated_at'],
                ),
              ) ==
              DeleteDecision.keepRemote ||
          await _hasNewerNotes(row.id, deletedAtMs);
    }
    ctx.ensureCurrent();
    if (keep) {
      // Edited elsewhere after the deletion: the edit wins. It is pushed at
      // once, so the real edit times decide and this run's pull brings the
      // newer copy before the user sees the old one.
      await _undelete(row);
      ctx.pulled++;
      final kept = await (_db.select(
        _db.songs,
      )..where((t) => t.id.equals(row.id))).getSingleOrNull();
      if (kept != null && kept.deletedAt == null) await _pushOne(kept);
      return;
    }
    if (remoteStamp != null) {
      await ctx.client.from('song_versions').delete().eq('id', row.id);
      ctx.pushed++;
    }
    await removeLocal([row.id]);
  }

  /// Whether another device wrote notes for the version after it was deleted
  /// here.
  Future<bool> _hasNewerNotes(String versionId, int deletedAtMs) async {
    final cloud = await ctx.client
        .from('scores')
        .select('id, updated_at, edited_at, deleted_at')
        .eq('version_id', versionId);
    final local = {
      for (final s in await (_db.select(
        _db.scores,
      )..where((t) => t.songId.equals(versionId))).get())
        s.id: s.remoteUpdatedAt,
    };
    return cloud.any(
      (score) =>
          score['deleted_at'] == null &&
          SyncPolicy.decideDelete(
                deletedAtMs: deletedAtMs,
                knownRemoteUpdatedAt: local[score['id']],
                remoteUpdatedAt: SyncPolicy.normalizeTimestamp(
                  score['updated_at'],
                ),
                remoteEditedMs: SyncPolicy.timestampMs(
                  score['edited_at'] ?? score['updated_at'],
                ),
              ) ==
              DeleteDecision.keepRemote,
    );
  }

  /// Takes back the deletion of [row].
  Future<void> _undelete(SongEntry row) async {
    final deletedAt = row.deletedAt!;
    // The previous app version moved the edit time to the deletion, which
    // would beat real edits made before it. `updatedAt` still has the time of
    // the last one.
    final movedByDelete = row.editedAtMs >= deletedAt.millisecondsSinceEpoch;
    final lastEdit = row.updatedAt.isBefore(deletedAt)
        ? row.updatedAt
        : deletedAt;
    await (_db.update(
      _db.songs,
    )..where((t) => t.id.equals(row.id) & t.deletedAt.isNotNull())).write(
      SongsCompanion(
        deletedAt: const Value(null),
        isDirty: const Value(true),
        editedAtMs: movedByDelete
            ? Value(lastEdit.millisecondsSinceEpoch)
            : const Value.absent(),
      ),
    );
  }

  // ---- Pull ---------------------------------------------------------------

  /// Downloads changed versions and removes the ones the account can no longer
  /// see. Returns what the backend showed.
  Future<CloudLinks> pull() async {
    final orgs = await ctx.client.rpc('my_organizations');
    final orgIds = [
      for (final o in (orgs as List<dynamic>)) (o as Map)['id'] as String,
    ];

    final stamps = <String, String>{};
    final mine = await ctx.fetchAll(
      (from, to) => ctx.client
          .from('song_versions')
          .select('id, updated_at')
          .eq('owner_id', _me)
          .order('id')
          .range(from, to),
    );
    for (final row in mine) {
      stamps[row['id'] as String] = SyncPolicy.normalizeTimestamp(
        row['updated_at'],
      );
    }

    final candidates = <String>{};
    final repertoires = <(String, String)>{};
    if (orgIds.isNotEmpty) {
      final repertoire = await ctx.fetchAll(
        (from, to) => ctx.client
            .from('organization_repertoire')
            .select('organization_id, version_id')
            .inFilter('organization_id', orgIds)
            .order('version_id')
            .order('organization_id')
            .range(from, to),
      );
      repertoires.addAll([
        for (final r in repertoire)
          (r['organization_id'] as String, r['version_id'] as String),
      ]);
      candidates.addAll([for (final (_, version) in repertoires) version]);
    }
    final referenced = await ctx.fetchAll(
      (from, to) => ctx.client
          .from('setlist_items')
          .select('id, version_id')
          .not('version_id', 'is', null)
          .order('id')
          .range(from, to),
    );
    final links = {
      for (final r in referenced) r['id'] as String: r['version_id'] as String,
    };
    candidates.addAll(links.values);
    // A link the cloud lost may be the only reason to ask about somebody else's
    // song: without this the device would drop the link and the song.
    candidates.addAll(await _personalSetlistSongs());
    candidates.removeAll(stamps.keys);

    // The backend only returns the candidates this account can read.
    for (final chunk in SyncPolicy.chunk(
      candidates.toList(),
      SyncContext.idChunkSize,
    )) {
      final rows = await ctx.client
          .from('song_versions')
          .select('id, updated_at')
          .inFilter('id', chunk);
      for (final row in rows) {
        stamps[row['id'] as String] = SyncPolicy.normalizeTimestamp(
          row['updated_at'],
        );
      }
    }

    await _takeBack(stamps.keys.toSet());

    final local = await _localRows();
    final changed = [
      for (final entry in stamps.entries)
        if (SyncPolicy.shouldApplyRemote(
          local: local[entry.key] == null ? null : _syncRow(local[entry.key]!),
          remoteUpdatedAt: entry.value,
        ))
          entry.key,
    ];
    for (final chunk in SyncPolicy.chunk(changed, SyncContext.rowChunkSize)) {
      final rows = await ctx.client
          .from('song_versions')
          .select(
            '*, songs(id, title, artist, created_by), '
            'version_shares(organization_id)',
          )
          .inFilter('id', chunk);
      // A deactivated account is shown no shares.
      await ctx.ensureAccount();
      ctx.ensureCurrent();
      await _db.transaction(() async {
        for (final row in rows) {
          final companion = songCompanionFromRemote(row, accountId: _me);
          final current = await (_db.select(
            _db.songs,
          )..where((t) => t.id.equals(row['id'] as String))).getSingleOrNull();
          // A local edit made while the download ran stays.
          if (current != null &&
              (current.isDirty || current.deletedAt != null)) {
            continue;
          }
          await _db.into(_db.songs).insertOnConflictUpdate(companion);
          ctx.pulled++;
        }
      });
    }

    // A version the user opened on purpose (Discover) stays while its viewer
    // is open, even though it is not in reach of the account.
    final pinned = ctx.pinnedIds();
    final stale = [
      for (final id in SyncPolicy.staleIds(
        local: [
          for (final row in local.values)
            if (row.accountId == _me) _syncRow(row),
        ],
        visibleIds: stamps.keys.toSet(),
      ))
        if (!pinned.contains(id)) id,
    ];
    if (stale.isNotEmpty) {
      await ctx.ensureAccount();
      ctx.ensureCurrent();
      ctx.pulled += await _removeStillStale(stale);
    }

    await _refreshWorks();
    return CloudLinks(
      shown: stamps.keys.toSet(),
      repertoire: repertoires,
      links: links,
    );
  }

  /// The songs in the personal setlists of this account on this device.
  Future<Set<String>> _personalSetlistSongs() async {
    final rows = await (_db.select(
      _db.setlists,
    )..where((t) => t.accountId.equals(_me) & t.organizationId.isNull())).get();
    return {
      for (final row in rows)
        for (final item in setlistFromRow(row).items)
          if (SyncPolicy.isUuid(item.songId)) item.songId,
    };
  }

  /// Takes back songs of mine that another account on this device holds, that
  /// the cloud no longer has and that have notes never sent: nothing else
  /// would reach those notes. The next push creates the song again, private.
  Future<void> _takeBack(Set<String> visibleIds) async {
    Future<List<SongEntry>> held() async {
      final rows =
          await (_db.select(_db.songs)..where(
                (t) =>
                    t.ownerId.equals(_me) &
                    t.accountId.equals(_me).not() &
                    // Never one deleted on this device.
                    t.deletedAt.isNull() &
                    t.remoteUpdatedAt.isNotNull(),
              ))
              .get();
      return [
        for (final row in rows)
          if (!visibleIds.contains(row.id) && await _hasUnsyncedNotes(row.id))
            row,
      ];
    }

    if ((await held()).isEmpty) return;
    await ctx.ensureAccount();
    ctx.ensureCurrent();
    await _db.transaction(() async {
      for (final row in await held()) {
        await (_db.update(_db.songs)..where((t) => t.id.equals(row.id))).write(
          SongsCompanion(
            accountId: Value(_me),
            isDirty: const Value(true),
            // The copy was somebody else's: it says nothing true about the
            // sharing, and a deleted song must not come back shared.
            visibility: const Value('private'),
            sharedOrganizationIdsJson: const Value('[]'),
            sharingDirty: const Value(false),
          ),
        );
        ctx.pulled++;
      }
    });
  }

  /// Keeps title and artist (and the creator) of cached versions in step with
  /// their song.
  Future<void> _refreshWorks() async {
    final rows =
        await (_db.select(_db.songs)..where(
              (t) =>
                  t.accountId.equals(_me) &
                  t.isDirty.equals(false) &
                  t.deletedAt.isNull() &
                  t.songWorkId.isNotNull(),
            ))
            .get();
    final byWork = <String, List<SongEntry>>{};
    for (final row in rows) {
      byWork.putIfAbsent(row.songWorkId!, () => []).add(row);
    }
    var accountChecked = false;
    for (final chunk in SyncPolicy.chunk(
      byWork.keys.toList(),
      SyncContext.idChunkSize,
    )) {
      final works = await ctx.client
          .from('songs')
          .select('id, title, artist, created_by')
          .inFilter('id', chunk);
      for (final work in works) {
        for (final row in byWork[work['id']] ?? const <SongEntry>[]) {
          final title = work['title'] as String;
          final artist = work['artist'] as String? ?? '';
          final creator = work['created_by'] as String?;
          if (row.title == title &&
              row.artist == artist &&
              row.songCreatorId == creator) {
            continue;
          }
          // A deactivated account may have had a rename refused: the server's
          // old title must not be written over it.
          if (!accountChecked) {
            await ctx.ensureAccount();
            accountChecked = true;
          }
          ctx.ensureCurrent();
          await (_db.update(
            _db.songs,
          )..where((t) => t.id.equals(row.id) & t.isDirty.equals(false))).write(
            SongsCompanion(
              title: Value(title),
              artist: Value(artist),
              songCreatorId: Value(creator),
            ),
          );
          ctx.pulled++;
        }
      }
    }
  }

  // ---- Helpers ------------------------------------------------------------

  Future<Map<String, SongEntry>> _localRows() async {
    final rows = await (_db.select(
      _db.songs,
    )..where((t) => t.accountId.equals(_me))).get();
    return {for (final row in rows) row.id: row};
  }

  SyncRow _syncRow(SongEntry row) => SyncRow(
    id: row.id,
    isDirty: row.isDirty,
    remoteUpdatedAt: row.remoteUpdatedAt,
    deletedAt: row.deletedAt,
  );

  /// Removes the versions of [ids] that are still clean, synced and not
  /// pinned, and returns how many: one may have been edited or opened while
  /// the account was checked.
  ///
  /// A version of mine with unsynced notes stays, marked to be sent again. One
  /// of somebody else with unsynced notes (the owner's, from before they signed
  /// out of this device) goes back to the owner's account, out of sight of
  /// this one.
  Future<int> _removeStillStale(List<String> ids) => _db.transaction(() async {
    final rows =
        await (_db.select(_db.songs)..where(
              (t) =>
                  t.id.isIn(ids) &
                  t.accountId.equals(_me) &
                  t.isDirty.equals(false) &
                  t.deletedAt.isNull() &
                  t.remoteUpdatedAt.isNotNull(),
            ))
            .get();
    final pinned = ctx.pinnedIds();
    final mine = <String>[];
    final others = <String>[];
    final handedBack = <SongEntry>[];
    for (final row in rows) {
      if (pinned.contains(row.id)) continue;
      if (row.ownerId != _me) {
        if (row.ownerId != null && await _hasUnsyncedNotes(row.id)) {
          handedBack.add(row);
        } else {
          others.add(row.id);
        }
      } else if (await _hasUnsyncedNotes(row.id)) {
        await (_db.update(_db.songs)..where((t) => t.id.equals(row.id))).write(
          const SongsCompanion(isDirty: Value(true)),
        );
      } else {
        mine.add(row.id);
      }
    }
    await removeLocal(mine);
    await _removeLocal(others, keepUnsyncedScores: true);
    await _handBack(handedBack);
    return mine.length + others.length + handedBack.length;
  });

  /// Gives [rows] back to their owner's account, keeping only the notes the
  /// cloud does not have. Runs in the caller's transaction.
  Future<void> _handBack(List<SongEntry> rows) async {
    for (final row in rows) {
      await (_db.delete(_db.scores)..where(
            (t) =>
                t.songId.equals(row.id) &
                t.isDirty.equals(false) &
                t.remoteUpdatedAt.isNotNull(),
          ))
          .go();
      await (_db.update(_db.songs)..where((t) => t.id.equals(row.id))).write(
        SongsCompanion(
          accountId: Value(row.ownerId),
          // As in [_takeBack]. The stale stamp makes the owner's pull download
          // the real sharing, if the cloud still has it.
          visibility: const Value('private'),
          sharedOrganizationIdsJson: const Value('[]'),
          remoteUpdatedAt: Value(_staleStamp),
        ),
      );
    }
    await _removeRecords([for (final row in rows) row.id]);
  }

  Future<bool> _hasUnsyncedNotes(String versionId) async =>
      (await (_db.select(_db.scores)..where(
                (t) => t.songId.equals(versionId) & t.deletedAt.isNull(),
              ))
              .get())
          .any(isUnsyncedScore);

  /// Deletes versions (and their scores) from the device.
  Future<void> removeLocal(List<String> ids) =>
      _removeLocal(ids, keepUnsyncedScores: false);

  Future<void> _removeLocal(
    List<String> ids, {
    required bool keepUnsyncedScores,
  }) async {
    await _db.transaction(() async {
      await (_db.delete(_db.scores)..where(
            (t) =>
                t.songId.isIn(ids) &
                (keepUnsyncedScores
                    ? t.isDirty.equals(false) & t.remoteUpdatedAt.isNotNull()
                    : const Constant(true)),
          ))
          .go();
      await (_db.delete(_db.songs)..where((t) => t.id.isIn(ids))).go();
      await _removeRecords(ids);
    });
  }

  /// Forgets what this account recorded about the notes of [ids].
  Future<void> _removeRecords(List<String> ids) =>
      (_db.delete(_db.cacheRecords)..where(
            (t) =>
                t.accountId.equals(_me) &
                t.recordKind.isIn(const [
                  CacheKind.scoreConflict,
                  CacheKind.scoresChecked,
                ]) &
                t.recordId.isIn(ids),
          ))
          .go();
}
