/// Battuta — Sync of setlists (personal and organization) and their entries.
///
/// A local setlist row carries its entries as JSON. On the backend an entry
/// links to a song version and keeps a title snapshot; when the server unlinks
/// it (the version was deleted or left the repertoire) the entry stays as a
/// read-only tombstone.
/// Organization setlists are read by members and written by admins; a push the
/// backend refuses is reported and does not stop the sync.
library;

import 'dart:convert';

import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/utils/logger.dart';
import 'package:battuta/features/repertoire/data/repositories/setlist_row_mapper.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/sync/data/local_data_claim.dart';
import 'package:battuta/features/sync/data/sync_context.dart';
import 'package:battuta/features/sync/data/sync_mappers.dart';
import 'package:battuta/features/sync/data/versions_sync.dart';
import 'package:battuta/features/sync/domain/services/sync_policy.dart';
import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

class SetlistsSync {
  SetlistsSync(this.ctx);

  final SyncContext ctx;

  AppDatabase get _db => ctx.db;
  String get _me => ctx.accountId;

  // ---- Push ---------------------------------------------------------------

  Future<void> push() async {
    final rows = await (_db.select(
      _db.setlists,
    )..where((t) => t.accountId.equals(_me) & t.isDirty.equals(true))).get();
    for (final row in rows) {
      if (SyncPolicy.isLocalOnly(row.id)) continue;
      await ctx.guardRow('setlist "${row.title}"', () => _pushOne(row));
    }
  }

  Future<void> _pushOne(SetlistEntry original) async {
    ctx.ensureCurrent();
    var row = original;

    if (row.deletedAt != null) {
      await _pushDelete(row);
      return;
    }

    final ids = await migrateSetlistIds(_db, row);
    if (ids.id != row.id || ids.itemsJson != row.itemsJson) {
      row = await (_db.select(
        _db.setlists,
      )..where((t) => t.id.equals(ids.id))).getSingle();
    }

    final remote = await ctx.client
        .from('setlists')
        .select('id, updated_at, edited_at')
        .eq('id', row.id)
        .maybeSingle();
    if (remote != null) {
      final decision = SyncPolicy.decidePush(
        localEditedMs: row.editedAtMs,
        knownRemoteUpdatedAt: row.remoteUpdatedAt,
        remoteUpdatedAt: SyncPolicy.normalizeTimestamp(remote['updated_at']),
        remoteEditedMs: SyncPolicy.timestampMs(
          remote['edited_at'] ?? remote['updated_at'],
        ),
      );
      if (decision == PushDecision.remoteWins) {
        ctx.ensureCurrent();
        await (_db.update(_db.setlists)..where((t) => t.id.equals(row.id)))
            .write(const SetlistsCompanion(isDirty: Value(false)));
        return;
      }
    }

    final fields = {
      'title': row.title,
      'description': row.description,
      'event_date': row.eventDate?.toUtc().toIso8601String(),
      'tags_json': row.tagsJson,
      'edited_at': SyncPolicy.editedAtText(row.editedAtMs),
    };
    if (remote == null) {
      await ctx.client.from('setlists').insert({
        'id': row.id,
        'created_by': _me,
        if (row.organizationId == null)
          'owner_id': _me
        else
          'organization_id': row.organizationId,
        ...fields,
      });
    } else {
      await ctx.client.from('setlists').update(fields).eq('id', row.id);
    }

    await _pushItems(row);

    // Touch the setlist last, so its `updated_at` is later than the entries and
    // another device that sees the new stamp also finds the new entries.
    final touched = await ctx.client
        .from('setlists')
        .update({'title': row.title})
        .eq('id', row.id)
        .select('updated_at')
        .single();
    final stamp = SyncPolicy.normalizeTimestamp(touched['updated_at']);

    ctx.ensureCurrent();
    await _db.transaction(() async {
      await (_db.update(_db.setlists)..where((t) => t.id.equals(row.id))).write(
        SetlistsCompanion(remoteUpdatedAt: Value(stamp)),
      );
      // Edited again while the request ran (its edit time moved on): it stays
      // dirty and goes out on the next sync.
      await (_db.update(_db.setlists)..where(
            (t) =>
                t.id.equals(row.id) &
                t.editedAtMs.equals(row.editedAtMs) &
                t.itemsJson.equals(row.itemsJson),
          ))
          .write(const SetlistsCompanion(isDirty: Value(false)));
    });
    ctx.pushed++;
  }

  /// Writes the entries. A link is written or left alone, never emptied: an
  /// entry keeps its song for life, so an empty one here only means that this
  /// device does not know it. The server alone empties links.
  Future<void> _pushItems(SetlistEntry row) async {
    final setlist = setlistFromRow(row);
    final organizationId = row.organizationId;
    final remoteItems = await ctx.client
        .from('setlist_items')
        .select()
        .eq('setlist_id', row.id);
    final remoteById = {for (final r in remoteItems) r['id'] as String: r};

    final songIds = {
      for (final i in setlist.items)
        if (i.songId.isNotEmpty) i.songId,
    };
    final songs = songIds.isEmpty
        ? const <SongEntry>[]
        : await (_db.select(_db.songs)..where((t) => t.id.isIn(songIds))).get();
    final holdable = await _holdable(organizationId, {
      ...songIds,
      // A personal entry can be refused for the link it already has.
      if (organizationId == null)
        for (final r in remoteItems)
          if (r['version_id'] case final String id) id,
    });
    // Another account's copy of a song says nothing to this one, unless the
    // cloud can link it: then it reads as its own.
    bool own(SongEntry s) => s.accountId == null || s.accountId == _me;
    final songsById = {
      for (final s in songs)
        if (own(s) || holdable.contains(s.id)) s.id: s,
    };

    final keep = <String>{};
    // Two writes: in one list, a row without the link key is sent as null.
    final linked = <Map<String, dynamic>>[];
    final asTheyAre = <Map<String, dynamic>>[];
    for (final local in setlist.items) {
      keep.add(local.id);
      final song = songsById[local.songId];
      final known = remoteById[local.id];
      var withLink = holdable.contains(local.songId);
      final versionId = withLink ? local.songId : null;
      // The server refuses any write that keeps a personal entry's link to a
      // song this account no longer sees, and one refused row would block the
      // whole setlist. Untouched, the entry is not written; changed, it loses
      // the link.
      final cloudLink = known?['version_id'] as String?;
      if (!withLink &&
          organizationId == null &&
          cloudLink != null &&
          !holdable.contains(cloudLink)) {
        if (_sameEntry(local, known!)) continue;
        withLink = true;
      }
      // With no song to describe an entry the backend has, its words stay: the
      // device's may be from before the song was renamed.
      final item = song == null && known != null
          ? _describedByCloud(local, known)
          : local;
      (withLink ? linked : asTheyAre).add(
        setlistItemPayload(
          item,
          setlistId: row.id,
          organizationId: organizationId,
          withLink: withLink,
          versionId: versionId,
          info: song == null
              ? null
              : ItemSongInfo(
                  title: song.title,
                  artist: song.artist,
                  label: song.label,
                  key: song.key,
                ),
        ),
      );
    }

    final obsolete = [
      for (final id in remoteById.keys)
        if (!keep.contains(id)) id,
    ];
    if (obsolete.isNotEmpty) {
      await ctx.client.from('setlist_items').delete().inFilter('id', obsolete);
    }
    for (final payloads in [linked, asTheyAre]) {
      if (payloads.isNotEmpty) {
        await ctx.client.from('setlist_items').upsert(payloads);
      }
    }
  }

  /// The songs among [ids] that an entry of this setlist can link to now: those
  /// in the organization's repertoire, or for a personal one those this account
  /// sees.
  Future<Set<String>> _holdable(String? organizationId, Set<String> ids) async {
    final asked = [
      for (final id in ids)
        if (SyncPolicy.isUuid(id)) id,
    ];
    final found = <String>{};
    for (final chunk in SyncPolicy.chunk(asked, SyncContext.idChunkSize)) {
      if (organizationId == null) {
        final rows = await ctx.client
            .from('song_versions')
            .select('id')
            .inFilter('id', chunk);
        found.addAll([for (final r in rows) r['id'] as String]);
      } else {
        final rows = await ctx.client
            .from('organization_repertoire')
            .select('version_id')
            .eq('organization_id', organizationId)
            .inFilter('version_id', chunk);
        found.addAll([for (final r in rows) r['version_id'] as String]);
      }
    }
    // A deactivated or missing account is shown less than there is.
    if (found.length < asked.length) await ctx.ensureAccount();
    return found;
  }

  /// [local] with the title, artist, label and key of the backend's entry, all
  /// four together. It keeps its own when the backend has no real title.
  static SetlistItem _describedByCloud(
    SetlistItem local,
    Map<String, dynamic> cloud,
  ) {
    final title = cloud['title_snapshot'] as String?;
    if (local.titleSnapshot != null && (title == null || title == 'Untitled')) {
      return local;
    }
    return SetlistItem(
      id: local.id,
      songId: local.songId,
      orderIndex: local.orderIndex,
      keyOverride: local.keyOverride,
      tempoOverride: local.tempoOverride,
      notes: local.notes,
      titleSnapshot: title,
      artistSnapshot: cloud['artist_snapshot'] as String?,
      labelSnapshot: cloud['label_snapshot'] as String?,
      keySnapshot: cloud['key_snapshot'] as String?,
    );
  }

  /// Whether what the user can change of an entry is as the cloud has it.
  static bool _sameEntry(SetlistItem local, Map<String, dynamic> cloud) =>
      (cloud['position'] as num?)?.toInt() == local.orderIndex &&
      cloud['key_override'] == local.keyOverride &&
      (cloud['tempo_override'] as num?)?.toInt() == local.tempoOverride &&
      cloud['notes'] == local.notes;

  Future<void> _pushDelete(SetlistEntry row) async {
    if (row.remoteUpdatedAt == null) {
      ctx.ensureCurrent();
      await (_db.delete(_db.setlists)..where((t) => t.id.equals(row.id))).go();
      return;
    }
    final remote = await ctx.client
        .from('setlists')
        .select('id, updated_at, edited_at')
        .eq('id', row.id)
        .maybeSingle();
    ctx.ensureCurrent();
    if (remote != null) {
      final decision = SyncPolicy.decideDelete(
        deletedAtMs: row.editedAtMs,
        knownRemoteUpdatedAt: row.remoteUpdatedAt,
        remoteUpdatedAt: SyncPolicy.normalizeTimestamp(remote['updated_at']),
        remoteEditedMs: SyncPolicy.timestampMs(
          remote['edited_at'] ?? remote['updated_at'],
        ),
      );
      if (decision == DeleteDecision.keepRemote) {
        // Edited on another device after the deletion: the edit wins.
        await (_db.update(
          _db.setlists,
        )..where((t) => t.id.equals(row.id))).write(
          const SetlistsCompanion(
            isDirty: Value(false),
            deletedAt: Value(null),
          ),
        );
        return;
      }
      await ctx.client.from('setlists').delete().eq('id', row.id);
      ctx.pushed++;
    }
    await (_db.delete(_db.setlists)..where((t) => t.id.equals(row.id))).go();
  }

  // ---- Pull ---------------------------------------------------------------

  /// Gives the cloud back the links it lost and this device still knows, for
  /// the clean setlists among [inCloud]. It only fills a link that is empty in
  /// the cloud: it adds and removes no entry, and leaves `edited_at` alone, so
  /// an edit not sent yet still wins.
  Future<void> _repair(Set<String> inCloud, CloudLinks cloud) async {
    final rows =
        await (_db.select(_db.setlists)..where(
              (t) =>
                  t.accountId.equals(_me) &
                  t.isDirty.equals(false) &
                  t.deletedAt.isNull(),
            ))
            .get();
    for (final row in rows) {
      if (!inCloud.contains(row.id)) continue;
      final lost = [
        for (final i in setlistFromRow(row).items)
          if (cloud.holdable(i.songId, row.organizationId) &&
              !cloud.links.containsKey(i.id))
            i,
      ];
      if (lost.isEmpty) continue;
      await ctx.guardRow(
        'setlist "${row.title}"',
        () => _repairOne(row.id, lost),
      );
    }
  }

  Future<void> _repairOne(String id, List<SetlistItem> lost) async {
    // Read again, after the downloads: an entry may have been removed or
    // linked since the listing, or another one may have the song by now.
    final setlist = await ctx.client
        .from('setlists')
        .select(
          'title, updated_at, '
          'setlist_items!setlist_items_setlist_fkey(id, version_id)',
        )
        .eq('id', id)
        .maybeSingle();
    if (setlist == null) return;
    final links = {
      for (final r
          in (setlist['setlist_items'] as List).cast<Map<String, dynamic>>())
        r['id'] as String: r['version_id'] as String?,
    };
    // The songs of the cloud's entries, and those this repair gives.
    final taken = {...links.values};

    var repaired = false;
    for (final item in lost) {
      if (!links.containsKey(item.id) ||
          links[item.id] != null ||
          !taken.add(item.songId)) {
        continue;
      }
      // One refused entry (its song just left) does not stop the others.
      await ctx.guardRow('setlist "${setlist['title']}"', () async {
        ctx.ensureCurrent();
        try {
          // Matches no row for a member who is not an administrator.
          final filled = await ctx.client
              .from('setlist_items')
              .update({'version_id': item.songId})
              .eq('id', item.id)
              .eq('setlist_id', id)
              .isFilter('version_id', null)
              .select('id');
          if (filled.isNotEmpty) repaired = true;
        } on PostgrestException catch (e) {
          // The server refuses the link itself (row security or a constraint).
          // The user changed nothing and can do nothing: the next sync looks
          // again.
          final code = e.code ?? '';
          if (code != '42501' && !code.startsWith('23')) rethrow;
          AppLogger.info('Setlist link not restored: ${e.message}');
        }
      });
    }
    if (!repaired) return;

    // A new stamp, so that older apps download the setlist. Not stored here:
    // this device downloads it once more. A setlist written since it was read
    // may have been downloaded before the link: it is read and touched again,
    // once.
    if (!await _touch(id, setlist)) {
      final again = await ctx.client
          .from('setlists')
          .select('title, updated_at')
          .eq('id', id)
          .maybeSingle();
      if (again != null) await _touch(id, again);
    }
    ctx.pushed++;
  }

  /// Gives the setlist a new stamp, unless it was written since [read], so
  /// that an older title never goes over a newer one.
  Future<bool> _touch(String id, Map<String, dynamic> read) async {
    ctx.ensureCurrent();
    final touched = await ctx.client
        .from('setlists')
        .update({'title': read['title']})
        .eq('id', id)
        .eq('updated_at', read['updated_at'] as String)
        .select('id');
    return touched.isNotEmpty;
  }

  /// Gives back to the downloaded [items] the song this device still has for an
  /// entry whose link the cloud emptied (an older app does), when the cloud can
  /// hold that link and no other entry already has the song. Writes nothing to
  /// the cloud: [_repair] or the next edit here sends it.
  List<SetlistItem> _keepForgotten(
    List<SetlistItem> items,
    Map<String, SetlistItem> previous,
    String? organizationId,
    CloudLinks cloud,
  ) {
    final taken = {for (final i in items) i.songId};
    return [
      for (final item in items)
        if (item.songId.isEmpty &&
            previous[item.id] != null &&
            cloud.holdable(previous[item.id]!.songId, organizationId) &&
            taken.add(previous[item.id]!.songId))
          item.copyWith(songId: previous[item.id]!.songId)
        else
          item,
    ];
  }

  /// [cloud] is what the version pull of this run saw.
  Future<void> pull(CloudLinks cloud) async {
    final remote = await ctx.fetchAll(
      (from, to) => ctx.client
          .from('setlists')
          .select('id, updated_at')
          .order('id')
          .range(from, to),
    );
    final stamps = {
      for (final r in remote)
        r['id'] as String: SyncPolicy.normalizeTimestamp(r['updated_at']),
    };

    final local = {
      for (final row in await (_db.select(
        _db.setlists,
      )..where((t) => t.accountId.equals(_me))).get())
        row.id: row,
    };
    SyncRow? syncRow(String id) {
      final row = local[id];
      return row == null
          ? null
          : SyncRow(
              id: id,
              isDirty: row.isDirty,
              remoteUpdatedAt: row.remoteUpdatedAt,
              deletedAt: row.deletedAt,
            );
    }

    // A clean copy that lost a link the cloud still has: the stamp says nothing
    // changed, so it is asked for again.
    bool forgot(SetlistEntry? row) =>
        row != null &&
        !row.isDirty &&
        row.deletedAt == null &&
        setlistFromRow(row).items
            .any((i) => i.songId.isEmpty && cloud.links.containsKey(i.id));

    final changed = [
      for (final entry in stamps.entries)
        if (SyncPolicy.shouldApplyRemote(
              local: syncRow(entry.key),
              remoteUpdatedAt: entry.value,
            ) ||
            forgot(local[entry.key]))
          entry.key,
    ];

    if (changed.isNotEmpty) {
      // Songs that only exist here.
      final localOnly = {
        for (final s
            in await (_db.select(_db.songs)..where(
                  (t) =>
                      t.accountId.isNull() |
                      (t.accountId.equals(_me) &
                          t.deletedAt.isNull() &
                          t.remoteUpdatedAt.isNull()),
                ))
                .get())
          s.id,
      };

      for (final chunk in SyncPolicy.chunk(changed, 25)) {
        final rows = await ctx.client
            .from('setlists')
            .select('*, setlist_items!setlist_items_setlist_fkey(*)')
            .inFilter('id', chunk);
        // A deactivated account is shown its setlists without their entries.
        await ctx.ensureAccount();
        ctx.ensureCurrent();
        await _db.transaction(() async {
          for (final row in rows) {
            final id = row['id'] as String;
            final current = await (_db.select(
              _db.setlists,
            )..where((t) => t.id.equals(id))).getSingleOrNull();
            if (current != null &&
                (current.isDirty || current.deletedAt != null)) {
              continue;
            }
            final previous = current == null
                ? const <String, SetlistItem>{}
                : {for (final i in setlistFromRow(current).items) i.id: i};
            final remoteItems =
                ((row['setlist_items'] as List?) ?? const [])
                    .cast<Map<String, dynamic>>()
                  ..sort(
                    (a, b) => ((a['position'] as num?) ?? 0).compareTo(
                      (b['position'] as num?) ?? 0,
                    ),
                  );
            var items = [
              for (var i = 0; i < remoteItems.length; i++)
                setlistItemFromRemote(
                  remoteItems[i],
                  localOnlySongIds: localOnly,
                  local: previous[remoteItems[i]['id']],
                ).copyWith(orderIndex: i),
            ];
            items = _keepForgotten(
              items,
              previous,
              row['organization_id'] as String?,
              cloud,
            );
            final stamp = SyncPolicy.normalizeTimestamp(row['updated_at']);
            await _db
                .into(_db.setlists)
                .insertOnConflictUpdate(
                  SetlistsCompanion(
                    id: Value(id),
                    title: Value(row['title'] as String? ?? 'Untitled'),
                    description: Value(row['description'] as String?),
                    eventDate: Value(
                      DateTime.tryParse('${row['event_date']}')?.toLocal(),
                    ),
                    itemsJson: Value(
                      jsonEncode([for (final i in items) i.toJson()]),
                    ),
                    tagsJson: Value(row['tags_json'] as String? ?? '[]'),
                    createdAt: Value(
                      DateTime.tryParse('${row['created_at']}') ??
                          DateTime.parse(stamp),
                    ),
                    updatedAt: Value(DateTime.parse(stamp)),
                    organizationId: Value(row['organization_id'] as String?),
                    isDirty: const Value(false),
                    deletedAt: const Value(null),
                    remoteUpdatedAt: Value(stamp),
                    accountId: Value(_me),
                    editedAtMs: Value(
                      SyncPolicy.timestampMs(row['edited_at'] ?? stamp),
                    ),
                  ),
                );
            ctx.pulled++;
          }
        });
      }
    }

    final stale = SyncPolicy.staleIds(
      local: [
        for (final row in local.values)
          SyncRow(
            id: row.id,
            isDirty: row.isDirty,
            remoteUpdatedAt: row.remoteUpdatedAt,
            deletedAt: row.deletedAt,
          ),
      ],
      visibleIds: stamps.keys.toSet(),
    );
    if (stale.isNotEmpty) {
      await ctx.ensureAccount();
      ctx.ensureCurrent();
      // Only the ones still clean: one may have been edited while the account
      // was checked.
      ctx.pulled +=
          await (_db.delete(_db.setlists)..where(
                (t) =>
                    t.id.isIn(stale) &
                    t.accountId.equals(_me) &
                    t.isDirty.equals(false) &
                    t.deletedAt.isNull() &
                    t.remoteUpdatedAt.isNotNull(),
              ))
              .go();
    }

    await _repair(stamps.keys.toSet(), cloud);
  }
}
