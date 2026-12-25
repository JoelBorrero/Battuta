/// Song detail page — displays a full song with sections, chords, and metadata.
///
/// This page provides the complete interactive lead sheet view for a song,
/// supporting real-time key transposition, PDF lead sheet printing/exporting,
/// MIDI generation, and direct navigation to edit or delete.
library;

import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/app/localization/backend_error_messages.dart';
import 'package:battuta/app/routes/app_routes.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/features/audio/presentation/widgets/practice_player_bar.dart';
import 'package:battuta/features/live_session/presentation/start_performance.dart';
import 'package:battuta/features/organizations/presentation/providers/active_organization_providers.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/repertoire/domain/entities/song_section.dart';
import 'package:battuta/features/repertoire/domain/repositories/song_repository.dart';
import 'package:battuta/features/repertoire/domain/services/song_import_export_service.dart';
import 'package:battuta/features/repertoire/domain/services/song_transposer.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_scope_providers.dart';
import 'package:battuta/features/repertoire/presentation/widgets/add_to_setlist_sheet.dart';
import 'package:battuta/features/repertoire/presentation/widgets/chord_lyrics_view.dart';
import 'package:battuta/features/repertoire/presentation/widgets/notes_warnings.dart';
import 'package:battuta/features/repertoire/presentation/widgets/song_changed_dialog.dart';
import 'package:battuta/features/repertoire/presentation/widgets/transpose_stepper_card.dart';
import 'package:battuta/features/repertoire/presentation/widgets/version_owner_text.dart';
import 'package:battuta/features/score/data/services/midi_file_exporter.dart';
import 'package:battuta/features/score/data/services/pdf_lead_sheet_generator.dart';
import 'package:battuta/features/score/domain/entities/pitch.dart';
import 'package:battuta/features/score/domain/entities/score.dart';
import 'package:battuta/features/score/domain/services/lead_sheet_pdf_service.dart';
import 'package:battuta/features/score/domain/services/midi_exporter_service.dart';
import 'package:battuta/features/score/presentation/services/tone_synthesizer.dart';
import 'package:battuta/features/score/presentation/widgets/staff_canvas.dart';
import 'package:battuta/features/settings/domain/stage_preferences.dart';
import 'package:battuta/features/settings/presentation/providers/stage_preferences_provider.dart';
import 'package:battuta/features/sharing/presentation/widgets/song_sharing_actions.dart';
import 'package:battuta/features/sharing/presentation/widgets/song_versions_section.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Displays the full detail view of a song.
class SongDetailPage extends ConsumerStatefulWidget {
  /// Creates a [SongDetailPage] for the given [songId].
  const SongDetailPage({required this.songId, super.key});

  /// The unique identifier of the song to display.
  final String songId;

  @override
  ConsumerState<SongDetailPage> createState() => _SongDetailPageState();
}

class _SongDetailPageState extends ConsumerState<SongDetailPage> {
  final _toneSynthesizer = ToneSynthesizer();
  int _transpositionSemitones = 0;
  bool _isExporting = false;
  bool _isSavingTransposition = false;
  SongViewMode _selectedViewMode = SongViewMode.both;

  /// The last song shown, kept while there is none.
  Song? _lastShown;

  /// The song Transpose & save is writing.
  Song? _saving;

  /// The song Transpose & save wrote, shown until the stored one arrives.
  Song? _saved;

  /// How many times the stored song has arrived.
  int _arrivals = 0;

  /// The account signed in, or the last one that was.
  String? _account;

  @override
  void initState() {
    super.initState();
    _account = ref.read(currentAccountIdProvider);
  }

  @override
  void dispose() {
    _toneSynthesizer.dispose();
    super.dispose();
  }

  void _showFailure(Object failure) {
    final l10n = AppLocalizations.of(context);
    if (!mounted || l10n == null) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(backendErrorMessage(l10n, failure))));
  }

  /// Flats are an explicit choice; otherwise the spelling follows the target
  /// key (`null`).
  bool? _preferSharps(StagePreferences prefs) =>
      prefs.preferFlats ? false : null;

  /// A preview over a chart the user has not seen is dropped, so that nobody
  /// saves a key they didn't see.
  void _onSong(AsyncValue<Song?> next) {
    if (!next.isLoading) _arrivals++;
    // Whatever arrives is newer than what was saved, or is what was saved.
    if (_saved != null && !next.isLoading) setState(() => _saved = null);
    final song = next.value;
    if (next.hasError || song == null) return;
    final before = _lastShown;
    _lastShown = song;
    if (before == null ||
        _transpositionSemitones == 0 ||
        _sameChart(before, song)) {
      return;
    }
    final own = _saving != null && _sameChart(_saving!, song);
    setState(() => _transpositionSemitones = 0);
    final l10n = AppLocalizations.of(context);
    if (own || l10n == null) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l10n.transposeResetNotice)));
  }

  /// Drops the preview of a save that wrote [saved] over the chart of
  /// [before]. The save often answers before the stored song has arrived:
  /// until then [saved] is shown, not the old key. Not so when a song arrived
  /// since the write started, at [arrivals]: it may be the old chart again,
  /// stored after the saved one.
  void _finishSave(Song saved, {required Song before, required int arrivals}) {
    final last = _lastShown;
    setState(() {
      _transpositionSemitones = 0;
      if (arrivals == _arrivals &&
          last != null &&
          _sameChart(last, before)) {
        _saved = saved;
        _lastShown = saved;
      }
    });
  }

  /// Writes the previewed transposition back to the song (owner only).
  Future<void> _saveTransposition(Song song) async {
    if (_isSavingTransposition ||
        _transpositionSemitones == 0 ||
        !song.isEditableBy(ref.read(currentAccountIdProvider))) {
      return;
    }
    final semitones = _transpositionSemitones;
    final preferSharps = _preferSharps(ref.read(stagePreferencesProvider));
    Song transposed(Song s) =>
        SongTransposer.transposeSong(s, semitones, preferSharps: preferSharps);
    final repository = ref.read(songRepositoryProvider);
    final notifier = ref.read(repertoireProvider.notifier);
    // The chart on screen, and the stored song it may replace.
    final mine = transposed(song);
    var opened = song;

    _isSavingTransposition = true;
    final scores = ref.read(scoreRepositoryProvider);
    final account = ref.read(currentAccountIdProvider);
    // Whether the user agreed that the saved notes are set aside.
    var warned = false;
    try {
      while (true) {
        final read = await repository.getSongById(song.id);
        if (!mounted) return;
        final error = read.getLeft().toNullable();
        if (error != null &&
            error.errorCode != BackendErrorCode.versionNotFound) {
          _showFailure(error);
          return;
        }
        final stored = read.toNullable();
        // The chart is still the one on screen: only its key moves, on the
        // stored song, and whatever else is newer stays.
        final sameAsShown = stored != null && _sameChart(stored, song);
        final next = sameAsShown
            ? transposed(stored)
            : stored == null
            ? mine
            : keepStoredNames(mine, opened: song, stored: stored);
        final base = sameAsShown ? stored : opened;

        // Somebody else's version is refused by the save, without questions.
        if (stored != null && stored.isEditableBy(account)) {
          final newer =
              !sameAsShown &&
              replacesNewerContent(
                next,
                opened: base,
                stored: stored,
                account: account,
              );
          var notes = await readNotesEffect(
            scores,
            before: stored,
            after: next,
          );
          // Chords a transposition leaves as they were (none, or "N.C."): the
          // notes go on fitting while the key moves away from them.
          final moved = transposed(stored);
          if (sameChordBasis(chordBasisOf(stored), chordBasisOf(moved)) &&
              sameChordBasis(chordBasisOf(stored), chordBasisOf(next)) &&
              _sameKey(next.key, moved.key)) {
            (await scores.getNotes(stored.id)).fold(
              (_) => notes = (effect: NotesEffect.unknown, stored: null),
              (read) {
                final kept = read.stored;
                if (kept != null && fittedScore(stored, kept.score) != null) {
                  notes = (effect: NotesEffect.stays, stored: kept);
                }
              },
            );
          }
          if (!mounted) return;
          final unwarned = notes.effect != NotesEffect.kept && !warned;
          if (newer || unwarned) {
            final kept = notes.stored;
            // Only notes that move to exactly these chords can move.
            final canMove =
                kept != null &&
                (notes.effect == NotesEffect.stays ||
                    notes.effect == NotesEffect.setAside &&
                        sameChordBasis(
                          chordBasisOf(moved),
                          chordBasisOf(next),
                        ));
            final choice = newer
                ? await askReplaceSongOverNotes(
                    context,
                    notes: notes.effect,
                    canMove: canMove,
                  )
                : await askSetNotesAside(
                    context,
                    notes.effect,
                    canMove: canMove,
                  );
            if (!mounted) return;
            if (choice == SaveChoice.cancel) {
              // Show what is stored now.
              if (newer) ref.invalidate(repertoireProvider);
              return;
            }
            if (newer) opened = stored;
            if (choice == SaveChoice.save) {
              // Read again: it may have changed while the question was open.
              warned = warned || notes.effect != NotesEffect.kept;
              continue;
            }
            // Both writes check what was read: anything newer asks again.
            _saving = next;
            final arrivals = _arrivals;
            final written = await scores.saveSongWithNotes(
              song.id,
              notes: transposeNotes(
                kept!.score,
                semitones,
                preferSharps: preferSharps ?? spellsSharps(transposed(stored)),
              ),
              expected: kept.revision,
              currentBasis: chordBasisOf(stored),
              saveSong: () => repository.saveSongIfUnchanged(
                next,
                opened: newer ? stored : base,
              ),
            );
            if (!mounted) return;
            final failure = written.getLeft().toNullable();
            if (failure != null) _saving = null;
            if (failure == null) {
              ref.invalidate(repertoireProvider);
              _finishSave(next, before: stored, arrivals: arrivals);
              return;
            }
            if (!const [
              BackendErrorCode.songChanged,
              BackendErrorCode.notesChanged,
              BackendErrorCode.chordsChanged,
            ].contains(failure.errorCode)) {
              _showFailure(failure);
              return;
            }
            continue;
          }
        }

        _saving = next;
        final arrivals = _arrivals;
        final failure = await notifier.updateSong(next, opened: base);
        if (!mounted) return;
        if (failure != null) _saving = null;
        if (failure == null) {
          _finishSave(next, before: stored ?? song, arrivals: arrivals);
          return;
        }
        if (failure.errorCode != BackendErrorCode.songChanged) {
          _showFailure(failure);
          return;
        }
      }
    } finally {
      _isSavingTransposition = false;
      _saving = null;
    }
  }

  /// Whether what a transposition moves is the same in both songs.
  static bool _sameChart(Song a, Song b) {
    List<SongSection> chart(Song song) => [
      for (final s in song.sections)
        s.copyWith(lyrics: null, rehearsalNotes: null),
    ];
    return a.key == b.key &&
        a.timeSignature == b.timeSignature &&
        const ListEquality<SongSection>().equals(chart(a), chart(b));
  }

  /// Whether two keys are the same, however each is spelled.
  static bool _sameKey(String a, String b) {
    // An octave up: the same key, always spelled the same way.
    String spelled(String key) =>
        SongTransposer.transposeChordString(key, 12);
    return spelled(a) == spelled(b);
  }

  /// Saves the aligned [lyrics] of the section at [position] in [opened], the
  /// song the sheet was opened on, onto the song as it is stored now. Answers
  /// whether it was saved; the sheet stays open otherwise.
  Future<bool> _saveAlignment(Song opened, int position, String lyrics) async {
    final repository = ref.read(songRepositoryProvider);
    final notifier = ref.read(repertoireProvider.notifier);
    final section = opened.sections[position];
    // The lyrics the user knows they are replacing.
    var seen = section.lyrics ?? '';

    while (true) {
      final read = await repository.getSongById(opened.id);
      if (!mounted) return false;
      final l10n =
          AppLocalizations.of(context) ??
          lookupAppLocalizations(const Locale('en'));
      final error = read.getLeft().toNullable();
      if (error != null &&
          error.errorCode != BackendErrorCode.versionNotFound) {
        await showSaveRefused(context, backendErrorMessage(l10n, error));
        return false;
      }
      // A song deleted meanwhile is saved again, as the editor does.
      final base = read.toNullable() ?? opened;
      final index = alignedSectionIndex(base.sections, section.id, position);
      if (index == null) {
        await showSaveRefused(context, l10n.songSectionGoneTitle);
        return false;
      }
      final current = base.sections[index].lyrics ?? '';
      if (current != seen && current != lyrics) {
        if (!await askReplaceSong(context) || !mounted) return false;
        seen = current;
        // Read again: it may have changed while the question was open.
        continue;
      }
      final failure = await notifier.updateSong(
        base.copyWith(
          sections: [
            for (final (i, s) in base.sections.indexed)
              if (i == index) s.copyWith(lyrics: lyrics) else s,
          ],
          updatedAt: DateTime.now(),
        ),
        opened: base,
      );
      if (failure == null) return true;
      if (!mounted) return false;
      if (failure.errorCode != BackendErrorCode.songChanged) {
        await showSaveRefused(context, backendErrorMessage(l10n, failure));
        return false;
      }
    }
  }

  Future<void> _copyToClipboard(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: BattutaBrand.of(context).success,
          content: Text(message),
        ),
      );
    }
  }

  Future<void> _onMenuSelected(String value, Song song, Song activeSong) async {
    final l10n = AppLocalizations.of(context);
    switch (value) {
      case 'transpose':
        await _saveTransposition(song);
      case 'notation':
        context.push('/repertoire/${song.id}/notation');
      case 'text':
        await _copyToClipboard(
          SongImportExportService.exportSongToPlainText(activeSong),
          l10n?.songCopiedText ??
              'Song lead sheet copied to clipboard (ChordPro)',
        );
      case 'json':
        final message = await withNotesNotice(
          l10n,
          ref.read(scoreRepositoryProvider),
          [song],
          l10n?.songCopiedJson ?? 'Song JSON copied to clipboard',
        );
        if (!mounted) return;
        await _copyToClipboard(
          // The stored song: the preview's key and chords under the same id
          // would replace the song with them when imported.
          SongImportExportService.exportSongToJson(song),
          message,
        );
      case 'pdf':
        await _export(
          song,
          activeSong,
          (score) => ref.read(leadSheetPdfProvider).shareLeadSheet(score),
          (error) =>
              l10n?.failedToExportPdf(error) ?? 'Failed to export PDF: $error',
        );
      case 'midi':
        await _export(
          song,
          activeSong,
          (score) => ref.read(midiExporterProvider).shareMidiFile(score),
          (error) =>
              l10n?.failedToExportMidi(error) ??
              'Failed to export MIDI: $error',
        );
      case 'delete':
        await _deleteSong(song);
    }
  }

  /// Hands [share] the score of [shown], the preview of [song], with the notes
  /// stored now. Makes no file when they can't be read.
  Future<void> _export(
    Song song,
    Song shown,
    Future<void> Function(Score score) share,
    String Function(String error) failed,
  ) async {
    final l10n =
        AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('en'));
    final semitones = _transpositionSemitones;
    final preferFlats = ref.read(stagePreferencesProvider).preferFlats;
    void showError(String error) =>
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(failed(error))));
    setState(() => _isExporting = true);
    try {
      final read = await ref.read(scoreRepositoryProvider).getNotes(song.id);
      if (!mounted) return;
      final error = read.getLeft().toNullable();
      if (error != null) {
        showError(backendErrorMessage(l10n, error));
        return;
      }
      final stored = read.toNullable()?.stored?.score;
      if (stored != null && fittedScore(song, stored) == null) {
        if (!await askExportFromChords(context) || !mounted) return;
      }
      await share(
        scoreForSong(song, shown, stored, semitones, preferFlats: preferFlats),
      );
    } catch (e) {
      if (mounted) showError(e.toString());
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _deleteSong(Song song) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n?.deleteSongTitle ?? 'Delete Song'),
        content: Text(
          l10n?.deleteSongConfirm(song.title) ??
              'Are you sure you want to delete "${song.title}"? This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n?.cancel ?? 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            child: Text(l10n?.delete ?? 'Delete'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      final failure = await ref
          .read(repertoireProvider.notifier)
          .deleteSong(song.id);
      if (failure != null) {
        _showFailure(failure);
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n?.deletedSongSuccess(song.title) ?? 'Deleted "${song.title}"',
            ),
          ),
        );
        try {
          context.go('/repertoire');
        } catch (_) {
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final brand = BattutaBrand.of(context);
    final songAsync = ref.watch(songByIdProvider(widget.songId));
    ref.listen(songByIdProvider(widget.songId), (_, next) => _onSong(next));
    ref.listen(currentAccountIdProvider, (_, next) => _account = next ?? _account);
    final l10n = AppLocalizations.of(context);

    return songAsync.when(
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (err, _) => Scaffold(
        appBar: AppBar(title: Text(l10n?.songDetail ?? 'Song Detail')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.error_outline,
                  size: 48,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(height: 12),
                Text(
                  '${l10n?.failedToLoadRepertoire ?? "Error loading song"}: $err',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () =>
                      ref.invalidate(songByIdProvider(widget.songId)),
                  child: Text(l10n?.retry ?? 'Retry'),
                ),
              ],
            ),
          ),
        ),
      ),
      data: (stored) {
        final song = stored == null ? null : _saved ?? stored;
        if (song == null) {
          return Scaffold(
            appBar: AppBar(title: Text(l10n?.songDetail ?? 'Song Detail')),
            body: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.music_off, size: 64, color: Colors.grey),
                    const SizedBox(height: 16),
                    Text(
                      l10n?.versionUnavailableTitle ??
                          'This version is no longer available',
                      key: const ValueKey('version_unavailable'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      ref.watch(currentAccountIdProvider) == null
                          // It may be the account's, hidden until a sign-in.
                          ? l10n?.versionSignedOutBody ??
                                'If it belongs to your account, sign in to '
                                    'see it again.'
                          : l10n?.versionUnavailableBody ??
                                'It was deleted, made private or is no longer '
                                    'shared with you.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => context.go('/repertoire'),
                      child: Text(
                        l10n?.backToRepertoire ?? 'Back to Repertoire',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        // The first one: the listener only hears the changes.
        _lastShown ??= song;
        // Only the owner edits a version; for anybody else this is a viewer.
        final canEdit = song.isEditableBy(ref.watch(currentAccountIdProvider));

        final prefs = ref.watch(stagePreferencesProvider);
        final activeSong = _transpositionSemitones == 0
            ? song
            : SongTransposer.transposeSong(
                song,
                _transpositionSemitones,
                preferSharps: _preferSharps(prefs),
              );

        final subtitle = [
          if (song.artist.trim().isNotEmpty) song.artist.trim(),
          '${l10n?.songOriginalKey(song.key) ?? 'Original: ${song.key}'}'
              '${song.tempo > 0 ? ' (${song.tempoLabel})' : ''}',
        ].join(' · ');
        final canTransposeAndSave = canEdit && _transpositionSemitones != 0;

        return Scaffold(
          appBar: AppBar(
            title: Text(l10n?.songScreenTitle ?? 'Song'),
            actions: [
              if (canEdit)
                IconButton(
                  key: const ValueKey('song_edit'),
                  icon: const Icon(Icons.edit_outlined),
                  tooltip: l10n?.editSong ?? 'Edit Song',
                  onPressed: () => context.push('/repertoire/${song.id}/edit'),
                ),
              PopupMenuButton<String>(
                key: const ValueKey('song_menu'),
                enabled: !_isExporting,
                icon: _isExporting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.more_vert),
                tooltip: l10n?.moreOptions ?? 'More options',
                onSelected: (value) => _onMenuSelected(value, song, activeSong),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'transpose',
                    enabled: canTransposeAndSave,
                    child: _MenuRow(
                      icon: Icons.tune,
                      label: l10n?.transposeAndSave ?? 'Transpose & save',
                    ),
                  ),
                  if (canEdit)
                    PopupMenuItem(
                      value: 'notation',
                      child: _MenuRow(
                        icon: Icons.queue_music,
                        label: l10n?.notationEditorTooltip ?? 'Notation Editor',
                      ),
                    ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'text',
                    child: _MenuRow(
                      icon: Icons.notes,
                      label:
                          l10n?.songCopyTextAction ??
                          'Copy Plain Text / ChordPro',
                    ),
                  ),
                  PopupMenuItem(
                    value: 'json',
                    child: _MenuRow(
                      icon: Icons.data_object,
                      label: l10n?.songCopyJsonAction ?? 'Copy JSON',
                    ),
                  ),
                  PopupMenuItem(
                    value: 'pdf',
                    child: _MenuRow(
                      icon: Icons.picture_as_pdf_outlined,
                      label: l10n?.exportPdfTooltip ?? 'Export PDF Lead Sheet',
                    ),
                  ),
                  PopupMenuItem(
                    value: 'midi',
                    child: _MenuRow(
                      icon: Icons.audiotrack_outlined,
                      label: l10n?.exportMidiTooltip ?? 'Export MIDI File',
                    ),
                  ),
                  if (canEdit) ...[
                    const PopupMenuDivider(),
                    PopupMenuItem(
                      value: 'delete',
                      child: _MenuRow(
                        icon: Icons.delete_outline,
                        label: l10n?.deleteSong ?? 'Delete Song',
                        color: brand.danger,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
          bottomNavigationBar: StageActionBar(
            children: [
              OutlinedButton(
                key: const ValueKey('song_go_live'),
                style: StageActionBar.secondary(context),
                onPressed: () => startPerformance(
                  context,
                  ref,
                  AppRoutes.performSong(song.id),
                ),
                child: Text(
                  l10n?.livePerfGoLive ?? 'Go live',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              FilledButton(
                key: const ValueKey('add_to_setlist'),
                style: StageActionBar.primary(),
                onPressed: () => showAddToSetlistSheet(context, song),
                child: Text(
                  l10n?.addToSetlist ?? 'Add to setlist',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(
              BattutaSpace.lg,
              BattutaSpace.xs,
              BattutaSpace.lg,
              BattutaSpace.xl,
            ),
            children: [
              if (!canEdit) _ReadOnlyVersionBanner(songId: song.id),
              NotesBanner(
                key: ValueKey('notes_banner_${song.id}'),
                song: song,
                canEdit: canEdit,
              ),

              // ── Title and subtitle ──
              Text(
                activeSong.title,
                style: TextStyle(
                  fontFamily: AppTheme.primaryFontFamily,
                  fontFamilyFallback: AppTheme.fontFamilyFallbacks,
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                  color: brand.ink,
                ),
              ),
              const SizedBox(height: BattutaSpace.xs),
              Text(
                subtitle,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: brand.inkMuted,
                ),
              ),
              const SizedBox(height: BattutaSpace.lg),

              // ── Key / BPM / Time ──
              StageStatRow(
                children: [
                  StageStatTile(
                    key: const ValueKey('stat_key'),
                    value: activeSong.key,
                    label: l10n?.keyLabel ?? 'Key',
                    mono: true,
                    accent: true,
                  ),
                  StageStatTile(
                    key: const ValueKey('stat_bpm'),
                    value: activeSong.tempo > 0 ? '${activeSong.tempo}' : '–',
                    label: l10n?.songStatBpm ?? 'BPM',
                  ),
                  StageStatTile(
                    key: const ValueKey('stat_time'),
                    value: activeSong.timeSignatureLabel,
                    label: l10n?.songStatTime ?? 'Time',
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // ── Transpose preview ──
              TransposeStepperCard(
                semitones: _transpositionSemitones,
                onChanged: (value) =>
                    setState(() => _transpositionSemitones = value),
              ),
              const SizedBox(height: BattutaSpace.md),

              // ── Sharing, fork and move ──
              SongSharingActions(song: song),

              // ── Other versions of this song ──
              if (song.songWorkId != null) ...[
                SongVersionsSection(
                  songWorkId: song.songWorkId!,
                  currentVersionId: song.id,
                  title: l10n?.versionsOtherTitle ?? 'Other versions',
                ),
                const SizedBox(height: BattutaSpace.md),
              ],

              // ── Practice audio ──
              PracticePlayerBar(song: activeSong),
              const SizedBox(height: BattutaSpace.md),

              // ── Tags and notes ──
              if (activeSong.tags.isNotEmpty) ...[
                Wrap(
                  spacing: BattutaSpace.sm,
                  runSpacing: BattutaSpace.sm,
                  children: [
                    for (final tag in activeSong.tags) _TagPill(label: tag),
                  ],
                ),
                const SizedBox(height: BattutaSpace.md),
              ],
              if (activeSong.notes != null && activeSong.notes!.isNotEmpty) ...[
                StageCard(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline,
                        size: 18,
                        color: brand.accentInk,
                      ),
                      const SizedBox(width: BattutaSpace.sm),
                      Expanded(
                        child: Text(
                          activeSong.notes!,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontStyle: FontStyle.italic,
                            color: brand.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: BattutaSpace.md),
              ],

              // ── View modes ──
              Wrap(
                spacing: BattutaSpace.sm,
                runSpacing: BattutaSpace.sm,
                children: [
                  for (final (mode, label) in [
                    (SongViewMode.both, l10n?.viewModeBoth ?? 'Both'),
                    (
                      SongViewMode.lyricsOnly,
                      l10n?.viewModeLyricsOnly ?? 'Lyrics Only',
                    ),
                    (
                      SongViewMode.chordsOnly,
                      l10n?.viewModeChordsOnly ?? 'Chords Only',
                    ),
                    (SongViewMode.staff, l10n?.musicalStaff ?? 'Musical Staff'),
                  ])
                    StageFilterPill(
                      label: label,
                      selected: _selectedViewMode == mode,
                      onTap: () => setState(() => _selectedViewMode = mode),
                    ),
                ],
              ),
              const SizedBox(height: BattutaSpace.lg),

              // ── Main Content: Both / Lyrics Only / Chords Only / Staff Notation ──
              if (_selectedViewMode == SongViewMode.staff)
                StageCard(
                  padding: const EdgeInsets.all(BattutaSpace.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: BattutaSpace.sm,
                        runSpacing: BattutaSpace.sm,
                        children: [
                          Text(
                            l10n?.interactiveNotationView ??
                                'Interactive Notation View',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (canEdit)
                            FilledButton.tonalIcon(
                              icon: const Icon(Icons.edit, size: 16),
                              label: Text(
                                l10n?.editInNotationEditor ??
                                    'Edit in Notation Editor',
                              ),
                              onPressed: () => context.push(
                                '/repertoire/${song.id}/notation',
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: BattutaSpace.md),
                      _NotesStaff(
                        song: song,
                        shown: activeSong,
                        semitones: _transpositionSemitones,
                        preferFlats: prefs.preferFlats,
                        onNoteTapped: _toneSynthesizer.playPitch,
                      ),
                    ],
                  ),
                )
              else
                ChordLyricsView(
                  song: activeSong,
                  // activeSong is already transposed; the view must not shift it again.
                  transpositionSemitones: 0,
                  viewMode: _selectedViewMode,
                  chartTextScale: prefs.chartTextScale,
                  preferSharps: !prefs.preferFlats,
                  // A transposed preview is not stored: editing the alignment
                  // of it would persist the shifted chords on top of the preview.
                  onSaveAlignment: canEdit && _transpositionSemitones == 0
                      ? _saveAlignment
                      : null,
                  account: () =>
                      ref.read(currentAccountIdProvider) ?? _account,
                ),
            ],
          ),
        );
      },
    );
  }
}

/// The PDF and MIDI writers of the song menu.
final leadSheetPdfProvider = Provider<LeadSheetPdfService>(
  (ref) => const PdfLeadSheetGenerator(),
);
final midiExporterProvider = Provider<MidiExporterService>(
  (ref) => const MidiFileExporter(),
);

/// The staff of [shown], the preview of [song], with the stored notes when they
/// fit. Notes that don't can be looked at instead of the chords' own.
class _NotesStaff extends ConsumerStatefulWidget {
  const _NotesStaff({
    required this.song,
    required this.shown,
    required this.semitones,
    required this.preferFlats,
    required this.onNoteTapped,
  });

  final Song song;
  final Song shown;
  final int semitones;
  final bool preferFlats;
  final void Function(Pitch pitch) onNoteTapped;

  @override
  ConsumerState<_NotesStaff> createState() => _NotesStaffState();
}

class _NotesStaffState extends ConsumerState<_NotesStaff> {
  bool _showSaved = false;

  @override
  Widget build(BuildContext context) {
    final l10n =
        AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('en'));
    final brand = BattutaBrand.of(context);
    final read = ref.watch(songNotesProvider(widget.song.id));
    // After a failed read, nothing read before is shown as the song's notes.
    final notes = read.hasError ? null : read.value;
    final stored = notes?.stored?.score;
    final mismatch = stored != null && fittedScore(widget.song, stored) == null;

    Widget notice(String text) => Padding(
      padding: const EdgeInsets.only(bottom: BattutaSpace.sm),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: brand.inkMuted),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (read.hasError) notice(l10n.notesUnreadStaff),
        if (notes?.mayBeMissing ?? false) notice(l10n.notesMayBeMissing),
        if (mismatch) ...[
          Wrap(
            spacing: BattutaSpace.sm,
            runSpacing: BattutaSpace.sm,
            children: [
              StageFilterPill(
                label: l10n.notesFromChords,
                selected: !_showSaved,
                onTap: () => setState(() => _showSaved = false),
              ),
              StageFilterPill(
                label: l10n.notesSaved,
                selected: _showSaved,
                onTap: () => setState(() => _showSaved = true),
              ),
            ],
          ),
          const SizedBox(height: BattutaSpace.sm),
        ],
        SizedBox(
          height: 380,
          // Never the chords' notes while the saved ones are still being read.
          child: read.isLoading && notes == null
              ? const Center(child: CircularProgressIndicator())
              : StaffCanvas(
                  score: mismatch && _showSaved
                      ? savedScore(
                          stored,
                          widget.shown,
                          widget.semitones,
                          preferFlats: widget.preferFlats,
                        )
                      : scoreForSong(
                          widget.song,
                          widget.shown,
                          stored,
                          widget.semitones,
                          preferFlats: widget.preferFlats,
                        ),
                  onNoteTapped: (note) => widget.onNoteTapped(note.pitch),
                ),
        ),
      ],
    );
  }
}

/// One row of the overflow menu: icon and label.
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

/// Small outlined tag pill.
class _TagPill extends StatelessWidget {
  const _TagPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final brand = BattutaBrand.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: BattutaSpace.sm,
        vertical: BattutaSpace.xxs,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(BattutaRadius.pill),
        border: Border.all(color: brand.border),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium
            ?.copyWith(color: brand.inkMuted),
      ),
    );
  }
}

/// Tells a viewer that the version belongs to somebody else.
class _ReadOnlyVersionBanner extends ConsumerWidget {
  const _ReadOnlyVersionBanner({required this.songId});

  final String songId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final brand = BattutaBrand.of(context);
    final entry = ref.watch(repertoireEntryOfVersionProvider(songId));
    final owner = entry == null
        ? l10n.ownedByName(l10n.ownerUnknown)
        : ownedByText(l10n, entry);
    return Container(
      key: const ValueKey('read_only_version_banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: brand.card,
        borderRadius: BattutaRadius.smAll,
        border: Border.all(color: brand.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.lock_outline, size: 18, color: brand.accentInk),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  owner,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: brand.ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.readOnlyVersionHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: brand.inkMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
