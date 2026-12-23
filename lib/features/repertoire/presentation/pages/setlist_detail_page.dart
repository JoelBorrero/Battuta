/// Battuta — Setlist Detail & Editor Page.
///
/// Displays an ordered worship/performance setlist with song list,
/// drag-to-reorder, song addition from repertoire, key overrides,
/// rehearsal notes, and confirmed deletion.
library;

import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/app/localization/backend_error_messages.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/core/errors/failures.dart';
import 'package:battuta/features/live_session/presentation/start_performance.dart';
import 'package:battuta/features/organizations/domain/entities/repertoire.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_scope_providers.dart';
import 'package:battuta/features/repertoire/presentation/widgets/add_songs_to_setlist_sheet.dart';
import 'package:battuta/features/repertoire/presentation/widgets/add_to_setlist_sheet.dart';
import 'package:battuta/features/repertoire/presentation/widgets/setlist_date_stamp.dart';
import 'package:battuta/features/repertoire/presentation/widgets/setlist_item_row.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

class SetlistDetailPage extends ConsumerStatefulWidget {
  const SetlistDetailPage({required this.setlistId, super.key});

  final String setlistId;

  @override
  ConsumerState<SetlistDetailPage> createState() => _SetlistDetailPageState();
}

class _SetlistDetailPageState extends ConsumerState<SetlistDetailPage> {
  /// The removals the Undo message on screen puts back.
  _Removals? _removals;

  /// The failures reported so far and the last one's message.
  int _failures = 0;
  String _lastFailure = '';

  void _confirmDeleteSetlist(Setlist setlist) {
    final l10n = AppLocalizations.of(context);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n?.deleteSetlistTitle ?? 'Delete Setlist?'),
        content: Text(
          l10n?.deleteSetlistConfirm(setlist.title) ??
              'Are you sure you want to delete "${setlist.title}"? This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n?.cancel ?? 'Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.stageRed),
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              Navigator.of(ctx).pop();
              try {
                await ref
                    .read(setlistsProvider.notifier)
                    .deleteSetlist(setlist.id);
              } catch (e) {
                if (l10n != null) {
                  messenger.showSnackBar(
                    SnackBar(content: Text(backendErrorMessage(l10n, e))),
                  );
                }
                return;
              }
              if (mounted) {
                context.pop();
              }
            },
            child: Text(l10n?.delete ?? 'Delete'),
          ),
        ],
      ),
    );
  }

  /// Runs [write]; a refusal (e.g. the role changed while the page was open)
  /// is shown instead of thrown. Returns whether it went through.
  Future<bool> _write(Future<void> Function(SetlistsNotifier) write) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context);
    final setlistId = widget.setlistId;
    var done = true;
    try {
      await write(ref.read(setlistsProvider.notifier));
    } catch (e) {
      done = false;
      if (l10n != null) {
        _failures++;
        _lastFailure = setlistErrorMessage(l10n, e);
        // An Undo that is up stays, unless this setlist refuses it too.
        final offered = _offered[messenger];
        final keepsUndo =
            offered != null &&
            offered.showing &&
            !(offered.setlistId == setlistId && _isRefusal(e));
        _showFailure(
          messenger,
          container,
          l10n,
          _lastFailure,
          keepsUndo ? offered : null,
        );
      }
    }
    // Through the container: the page may be gone by now.
    container.invalidate(setlistByIdProvider(setlistId));
    return done;
  }

  void _showEditInfoDialog(Setlist setlist) {
    final l10n = AppLocalizations.of(context);
    final titleController = TextEditingController(text: setlist.title);
    final descController = TextEditingController(
      text: setlist.description ?? '',
    );

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n?.editSetlist ?? 'Edit Setlist'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleController,
              decoration: InputDecoration(
                labelText: l10n?.setlistTitleField ?? 'Setlist Title',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: descController,
              decoration: InputDecoration(
                labelText: l10n?.descriptionNotesField ?? 'Description / Notes',
                border: const OutlineInputBorder(),
              ),
              maxLines: 2,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n?.cancel ?? 'Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final newTitle = titleController.text.trim();
              final newDesc = descController.text.trim();
              Navigator.of(ctx).pop();
              if (newTitle.isNotEmpty) {
                await _write(
                  (notifier) => notifier.change(
                    setlist.id,
                    // Built anew: `copyWith` can't clear the description.
                    (stored) => Setlist(
                      id: stored.id,
                      title: newTitle,
                      description: newDesc.isEmpty ? null : newDesc,
                      eventDate: stored.eventDate,
                      items: stored.items,
                      tags: stored.tags,
                      createdAt: stored.createdAt,
                      updatedAt: stored.updatedAt,
                      organizationId: stored.organizationId,
                    ),
                  ),
                );
              }
            },
            child: Text(l10n?.save ?? 'Save'),
          ),
        ],
      ),
    );
  }

  void _showAddSongDialog(Setlist setlist, List<Song> allSongs) {
    final existingSongIds = setlist.items.map((i) => i.songId).toSet();
    final available = allSongs
        .where((s) => !existingSongIds.contains(s.id))
        .toList();

    showAddSongsToSetlistSheet(
      context,
      available: available,
      libraryIsEmpty: allSongs.isEmpty,
      onPick: (song, _) {
        final newItem = SetlistItem(
          id: const Uuid().v4(),
          songId: song.id,
          orderIndex: 0,
        );
        _write(
          (notifier) => notifier.changeItems(
            setlist.id,
            (items) => items.any((i) => i.songId == song.id)
                ? items
                : [...items, newItem],
          ),
        );
      },
    );
  }

  Future<void> _removeSongFromSetlist(SetlistItem item, String title) async {
    // Taken now: the page may be left while the removal is saved, and Undo
    // must still work then.
    final l10n =
        AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('en'));
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context);
    final setlistId = widget.setlistId;
    final failuresAtTap = _failures;

    _Removal? removal;
    final done = await _write(
      (notifier) => notifier.changeItems(setlistId, (items) {
        final index = items.indexWhere((i) => i.id == item.id);
        // Gone, or stored under another id by now: nothing to undo.
        if (index < 0) return items;
        removal = (
          item: items[index],
          index: index,
          previousId: index > 0 ? items[index - 1].id : null,
          nextId: index + 1 < items.length ? items[index + 1].id : null,
        );
        return [...items]..removeAt(index);
      }),
    );
    final removed = removal;
    if (!done || removed == null) return;

    var batch = _removals;
    if (batch == null || !batch.showing || batch.setlistId != setlistId) {
      batch = _removals = _Removals(setlistId);
    }
    batch.entries.add(removed);
    final summary = batch.entries.length == 1
        ? l10n.removedFromSetlist(title)
        : l10n.songsRemoved(batch.entries.length);
    _offerUndo(
      messenger,
      container,
      l10n,
      batch,
      // A failure reported after this tap has had no time to be read: it goes
      // on the message that replaces it.
      _failures == failuresAtTap ? summary : '$_lastFailure\n$summary',
    );
  }

  void _reorderSongs(Setlist setlist, int oldIndex, int newIndex) {
    // The move as it was drawn; what is stored may have changed since.
    final drawn = [...setlist.items];
    final moved = drawn.removeAt(oldIndex);
    drawn.insert(newIndex, moved);
    final previousId = newIndex > 0 ? drawn[newIndex - 1].id : null;
    final nextId = newIndex + 1 < drawn.length ? drawn[newIndex + 1].id : null;

    _write(
      (notifier) => notifier.changeItems(setlist.id, (items) {
        final index = items.indexWhere((i) => i.id == moved.id);
        if (index < 0) return items;
        return _insertedBeside(
          [...items]..removeAt(index),
          items[index],
          previousId: previousId,
          nextId: nextId,
          index: newIndex,
        );
      }),
    );
  }

  /// Tempo that counts for [item]: its override, else the song's own.
  static int _tempoOf(SetlistItem item, Song? song) =>
      item.tempoOverride ?? song?.tempo ?? 0;

  /// Average of the known tempos, or `null` when no song has a BPM.
  static int? _averageBpm(Setlist setlist, Map<String, Song> songs) {
    final tempos = [
      for (final item in setlist.items)
        if (_tempoOf(item, songs[item.songId]) > 0)
          _tempoOf(item, songs[item.songId]),
    ];
    if (tempos.isEmpty) return null;
    return (tempos.reduce((a, b) => a + b) / tempos.length).round();
  }

  @override
  Widget build(BuildContext context) {
    final setlistAsync = ref.watch(setlistByIdProvider(widget.setlistId));
    final repertoire = ref.watch(repertoireProvider).value ?? const [];
    final l10n = AppLocalizations.of(context);
    final brand = BattutaBrand.of(context);

    final songMap = {for (final s in repertoire) s.id: s};
    final isOrgAdmin = ref.watch(organizationAdminCheckProvider);
    // Personal setlists are mine; an organization's are edited by its admins.
    bool canEditSetlist(Setlist s) =>
        s.organizationId == null || isOrgAdmin(s.organizationId!);
    // Organization setlists are built from the organization's repertoire.
    List<Song> pickerSongs(Setlist s) {
      final organizationId = s.organizationId;
      // Personal setlists draw from my library, not other owners' versions.
      if (organizationId == null) {
        return ref.watch(myLibraryProvider).value ?? const [];
      }
      final inRepertoire = {
        for (final RepertoireEntry e
            in ref
                    .watch(organizationRepertoireProvider(organizationId))
                    .value ??
                const <RepertoireEntry>[])
          e.versionId,
      };
      return [
        for (final song in repertoire)
          if (inRepertoire.contains(song.id)) song,
      ];
    }

    final loaded = setlistAsync.value;
    final canEdit = loaded != null && canEditSetlist(loaded);
    final pickable = loaded == null ? const <Song>[] : pickerSongs(loaded);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n?.setlistTitle ?? 'Setlist'),
        actions: [
          if (loaded != null && canEdit) ...[
            IconButton(
              key: const ValueKey('setlist_add_songs'),
              icon: const Icon(Icons.add),
              tooltip: l10n?.addSongToSetlist ?? 'Add Song to Setlist',
              onPressed: () => _showAddSongDialog(loaded, pickable),
            ),
            PopupMenuButton<String>(
              key: const ValueKey('setlist_menu'),
              icon: const Icon(Icons.more_vert),
              tooltip: l10n?.moreOptions ?? 'More options',
              onSelected: (value) => switch (value) {
                'edit' => _showEditInfoDialog(loaded),
                'delete' => _confirmDeleteSetlist(loaded),
                _ => null,
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: 'edit',
                  child: _MenuRow(
                    icon: Icons.edit_outlined,
                    label: l10n?.editSetlistInfoTooltip ?? 'Edit setlist info',
                  ),
                ),
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: 'delete',
                  child: _MenuRow(
                    icon: Icons.delete_outline,
                    label: l10n?.deleteSetlistTooltip ?? 'Delete setlist',
                    color: brand.danger,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
      bottomNavigationBar: loaded == null
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!canEdit)
                  _ReadOnlyBar(
                    message:
                        l10n?.setlistReadOnlyNotice ??
                        'Only organization admins can edit this setlist.',
                  ),
                _StartLiveBar(
                  hasSongs: loaded.items.isNotEmpty,
                  onStart: () => startPerformance(
                    context,
                    ref,
                    AppRoutes.performSetlist(loaded.id),
                  ),
                ),
              ],
            ),
      body: setlistAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Text(
            '${l10n?.failedToLoadRepertoire ?? "Error loading setlist"}: $e',
          ),
        ),
        data: (setlist) {
          if (setlist == null) {
            return Center(
              child: Text(l10n?.noSetlistsYet ?? 'Setlist not found.'),
            );
          }

          final items = setlist.items;
          final averageBpm = _averageBpm(setlist, songMap);
          final description = setlist.description?.trim() ?? '';

          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  BattutaSpace.lg,
                  BattutaSpace.xs,
                  BattutaSpace.lg,
                  0,
                ),
                sliver: SliverList.list(
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (setlist.eventDate != null) ...[
                          SetlistDateStamp(
                            key: const ValueKey('setlist_date_stamp'),
                            date: setlist.eventDate!,
                            large: true,
                          ),
                          const SizedBox(width: 14),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                setlist.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: AppTheme.primaryFontFamily,
                                  fontFamilyFallback:
                                      AppTheme.fontFamilyFallbacks,
                                  fontSize: 24,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.4,
                                  height: 1.2,
                                  color: brand.ink,
                                ),
                              ),
                              if (description.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(
                                    top: BattutaSpace.xs,
                                  ),
                                  child: Text(
                                    description,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: brand.inkMuted,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: BattutaSpace.lg),
                    StageStatRow(
                      children: [
                        StageStatTile(
                          key: const ValueKey('setlist_stat_songs'),
                          value: '${items.length}',
                          label: l10n?.setlistStatSongs ?? 'Songs',
                        ),
                        StageStatTile(
                          key: const ValueKey('setlist_stat_bpm'),
                          value: averageBpm?.toString() ?? '–',
                          label: l10n?.setlistStatAvgBpm ?? 'Avg BPM',
                        ),
                      ],
                    ),
                    if (items.isNotEmpty)
                      StageSectionHeader(
                        title: l10n?.setlistOrderHeader ?? 'Order',
                        padding: const EdgeInsets.only(
                          top: BattutaSpace.xl,
                          bottom: BattutaSpace.sm,
                        ),
                        trailing: canEdit
                            ? Text(
                                l10n?.setlistDragHint ?? 'Drag to reorder',
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: brand.inkMuted,
                                ),
                              )
                            : null,
                      ),
                  ],
                ),
              ),
              if (items.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: StageEmptyState(
                    icon: Icons.queue_music,
                    title:
                        l10n?.setlistEmpty ?? 'This setlist has no songs yet.',
                    message: canEdit
                        ? (l10n?.tapAddSongHint ??
                              'Tap + to add songs and build your set.')
                        : null,
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(
                    BattutaSpace.lg,
                    0,
                    BattutaSpace.lg,
                    BattutaSpace.xl,
                  ),
                  sliver: SliverReorderableList(
                    itemCount: items.length,
                    proxyDecorator: (child, index, animation) => child,
                    onReorderItem: (oldIndex, newIndex) {
                      if (!canEdit) return;
                      _reorderSongs(setlist, oldIndex, newIndex);
                    },
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final song = songMap[item.songId];
                      final row = _buildRow(
                        context,
                        setlist: setlist,
                        index: index,
                        song: song,
                        canEdit: canEdit,
                      );
                      return KeyedSubtree(
                        key: ValueKey(item.id),
                        child: canEdit
                            ? ReorderableDelayedDragStartListener(
                                index: index,
                                child: row,
                              )
                            : row,
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildRow(
    BuildContext context, {
    required Setlist setlist,
    required int index,
    required Song? song,
    required bool canEdit,
  }) {
    final l10n = AppLocalizations.of(context);
    final brand = BattutaBrand.of(context);
    final item = setlist.items[index];

    final artist = (song?.artist ?? item.artistSnapshot ?? '').trim();
    final tempo = _tempoOf(item, song);
    final meta = [
      if (artist.isNotEmpty) artist,
      if (tempo > 0) '$tempo BPM',
    ].join(' · ');
    final note = item.notes;
    final title = song?.title ?? item.titleSnapshot ?? 'Song (${item.songId})';

    return SetlistItemRow(
      number: index + 1,
      title: title,
      meta: meta.isNotEmpty
          ? meta
          : (song == null ? (l10n?.unknownArtist ?? 'Unknown artist') : null),
      note: note != null && note.isNotEmpty
          ? (l10n?.setlistItemNote(note) ?? 'Note: $note')
          : null,
      musicalKey: item.keyOverride ?? song?.key ?? item.keySnapshot,
      isFirst: index == 0,
      isLast: index == setlist.items.length - 1,
      onTap: song == null
          ? null
          : () => context.push(AppRoutes.songDetail(song.id)),
      onRemove: canEdit ? () => _removeSongFromSetlist(item, title) : null,
      removeTooltip: l10n?.removeFromSetlistTooltip ?? 'Remove from setlist',
      dragHandle: canEdit
          ? ReorderableDragStartListener(
              index: index,
              child: SizedBox(
                key: ValueKey('setlist_drag_handle_$index'),
                width: BattutaSpace.minTouchTarget,
                height: BattutaSpace.minTouchTarget,
                child: Icon(Icons.drag_handle, size: 20, color: brand.inkMuted),
              ),
            )
          : null,
    );
  }
}

/// A removed entry and where it was.
typedef _Removal = ({
  SetlistItem item,
  int index,
  String? previousId,
  String? nextId,
});

/// The removals from one setlist that share an Undo message.
class _Removals {
  _Removals(this.setlistId);

  final String setlistId;
  final List<_Removal> entries = [];

  /// Whether the message that undoes them is still up: one more joins it.
  bool showing = false;

  /// Counts the messages, so a replaced one does not close the new one.
  int messages = 0;
}

/// The batch last offered on each messenger, whichever page offered it.
final _offered = Expando<_Removals>();

/// Whether trying again cannot work.
bool _isRefusal(Object error) =>
    error is SetlistGoneException ||
    (error is Failure &&
        (error.errorCode == BackendErrorCode.notAdmin ||
            error.errorCode == BackendErrorCode.notOwner));

/// Shows [text] at once, so that nothing that follows can drop it unseen, with
/// the Undo of [batch] when there is one.
void _showFailure(
  ScaffoldMessengerState messenger,
  ProviderContainer container,
  AppLocalizations l10n,
  String text,
  _Removals? batch,
) {
  if (batch != null) {
    _offerUndo(messenger, container, l10n, batch, text);
    return;
  }
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// [items] with [item] put after [previousId], else before [nextId], else at
/// [index].
List<SetlistItem> _insertedBeside(
  List<SetlistItem> items,
  SetlistItem item, {
  required String? previousId,
  required String? nextId,
  required int index,
}) {
  var at = items.indexWhere((i) => i.id == previousId) + 1;
  if (at == 0) at = items.indexWhere((i) => i.id == nextId);
  if (at < 0) at = index.clamp(0, items.length);
  return [...items]..insert(at, item);
}

/// Shows [text] with an Undo for [batch], in front of whatever else is up.
/// It uses nothing of the page, which may be gone when Undo is tapped.
void _offerUndo(
  ScaffoldMessengerState messenger,
  ProviderContainer container,
  AppLocalizations l10n,
  _Removals batch,
  String text,
) {
  // Or Undo waits behind the message that is up, and those waiting with it.
  messenger.clearSnackBars();
  final message = ++batch.messages;
  batch.showing = true;
  _offered[messenger] = batch;
  messenger
      .showSnackBar(
        SnackBar(
          content: Text(
            text,
            // A failure carried along takes lines of its own.
            maxLines: text.contains('\n') ? 6 : 3,
            overflow: TextOverflow.ellipsis,
          ),
          duration: const Duration(seconds: 10),
          // With an action, a message otherwise stays until it is dismissed.
          persist: false,
          action: SnackBarAction(
            label: l10n.undo,
            // The message is dark in both themes.
            textColor: AppTheme.amberAccent,
            onPressed: () => _undo(messenger, container, l10n, batch),
          ),
        ),
      )
      .closed
      .then((_) {
        if (batch.messages == message) batch.showing = false;
      });
}

/// Puts the removed songs of [batch] back into the setlist as it is now.
Future<void> _undo(
  ScaffoldMessengerState messenger,
  ProviderContainer container,
  AppLocalizations l10n,
  _Removals batch,
) async {
  batch.showing = false;
  try {
    await container.read(setlistsProvider.notifier).changeItems(
      batch.setlistId,
      (items) {
        var result = items;
        // Last removed first, so each finds the neighbours it had.
        for (final removal in batch.entries.reversed) {
          if (result.any((i) => i.id == removal.item.id)) continue;
          result = _insertedBeside(
            result,
            removal.item,
            previousId: removal.previousId,
            nextId: removal.nextId,
            index: removal.index,
          );
        }
        return result;
      },
    );
  } catch (e) {
    _showFailure(
      messenger,
      container,
      l10n,
      setlistErrorMessage(l10n, e),
      _isRefusal(e) ? null : batch,
    );
  }
  container.invalidate(setlistByIdProvider(batch.setlistId));
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: 10),
        Flexible(
          child: Text(label, style: TextStyle(color: color)),
        ),
      ],
    );
  }
}

/// Bottom action: perform the setlist. Disabled, with a hint, when it is empty.
class _StartLiveBar extends StatelessWidget {
  const _StartLiveBar({required this.hasSongs, required this.onStart});

  final bool hasSongs;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final brand = BattutaBrand.of(context);
    return StageActionBar(
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!hasSongs) ...[
              Text(
                l10n?.livePerfStartEmptyHint ??
                    'Add songs to this setlist to go live.',
                key: const ValueKey('setlist_start_live_hint'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: brand.inkMuted),
              ),
              const SizedBox(height: BattutaSpace.sm),
            ],
            FilledButton.icon(
              key: const ValueKey('setlist_start_live'),
              style: StageActionBar.primary(),
              icon: const Icon(Icons.play_arrow),
              label: Text(
                l10n?.livePerfStartSession ?? 'Start live session',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onPressed: hasSongs ? onStart : null,
            ),
          ],
        ),
      ],
    );
  }
}

/// Bottom notice shown when the setlist is read-only.
class _ReadOnlyBar extends StatelessWidget {
  const _ReadOnlyBar({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final brand = BattutaBrand.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: brand.canvas,
        border: Border(top: BorderSide(color: brand.border)),
      ),
      child: SafeArea(
        top: false,
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.all(BattutaSpace.lg),
          child: Row(
            children: [
              Icon(Icons.lock_outline, size: 18, color: brand.inkMuted),
              const SizedBox(width: BattutaSpace.sm),
              Expanded(
                child: Text(
                  message,
                  key: const ValueKey('setlist_read_only_notice'),
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: brand.inkMuted),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
