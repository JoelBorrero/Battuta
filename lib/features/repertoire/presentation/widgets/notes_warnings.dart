/// Battuta — What the app says about saved notes outside the notation editor.
library;

import 'package:battuta/app/design_system/design_system.dart';
import 'package:battuta/app/localization/backend_error_messages.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/core/errors/backend_error_code.dart';
import 'package:battuta/features/repertoire/domain/entities/song.dart';
import 'package:battuta/features/repertoire/domain/entities/song_notes.dart';
import 'package:battuta/features/repertoire/presentation/widgets/song_changed_dialog.dart';
import 'package:battuta/features/score/domain/repositories/score_repository.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('en'));

/// What saving [after] over [before] does to the song's saved notes, and the
/// notes it read. Notes that can't be read answer [NotesEffect.unknown].
Future<({NotesEffect effect, StoredNotes? stored})> readNotesEffect(
  ScoreRepository scores, {
  required Song before,
  required Song after,
}) async {
  // The same chords: nothing to read, and nothing to ask.
  if (sameChordBasis(chordBasisOf(before), chordBasisOf(after))) {
    return (effect: NotesEffect.kept, stored: null);
  }
  return (await scores.getNotes(before.id))
      .fold((_) => (effect: NotesEffect.unknown, stored: null), (notes) {
        final stored = notes.stored;
        final aside =
            stored != null &&
            setsNotesAside(stored.score, before: before, after: after);
        return (
          effect: aside ? NotesEffect.setAside : NotesEffect.kept,
          stored: stored,
        );
      });
}

/// Asks before a save that sets the saved notes aside. [canMove] offers to move
/// them with the chords instead.
Future<SaveChoice> askSetNotesAside(
  BuildContext context,
  NotesEffect notes, {
  bool canMove = false,
}) {
  final l10n = _l10n(context);
  final (title, body) = switch (notes) {
    NotesEffect.unknown => (l10n.notesUnreadTitle, l10n.notesUnreadHint),
    NotesEffect.stays => (l10n.notesStayTitle, l10n.notesStayBody),
    _ => (l10n.notesSetAsideTitle, l10n.notesSetAsideBody),
  };
  return askSaveQuestion(
    context,
    title: title,
    body: body,
    saveLabel: l10n.notesSaveChords,
    canMove: canMove,
  );
}

/// Asks before an export that leaves the saved notes out.
Future<bool> askExportFromChords(BuildContext context) async {
  final l10n = _l10n(context);
  final choice = await askSaveQuestion(
    context,
    title: l10n.notesExportTitle,
    body: l10n.notesExportBody,
    saveLabel: l10n.notesExportFromChords,
  );
  return choice == SaveChoice.save;
}

/// [message] about a copy of [songs], saying that their notes are not in it
/// when any has notes, or may have.
Future<String> withNotesNotice(
  AppLocalizations? l10n,
  ScoreRepository scores,
  Iterable<Song> songs,
  String message,
) async {
  final strings = l10n ?? lookupAppLocalizations(const Locale('en'));
  for (final song in songs) {
    final hasNotes = (await scores.getNotes(song.id)).fold(
      (_) => true,
      (notes) => notes.stored != null || notes.cloud != null,
    );
    if (hasNotes) return '$message. ${strings.notesNotIncluded}';
  }
  return message;
}

/// The banner of a song's notes, one at a time: two copies to choose from, or
/// saved notes that no longer match the chords.
class NotesBanner extends ConsumerStatefulWidget {
  const NotesBanner({required this.song, required this.canEdit, super.key});

  final Song song;

  /// Whether the user may choose between the copies.
  final bool canEdit;

  @override
  ConsumerState<NotesBanner> createState() => _NotesBannerState();
}

class _NotesBannerState extends ConsumerState<NotesBanner>
    with AutomaticKeepAliveClientMixin {
  /// The cloud copy the user left for later.
  CloudNotesRevision? _postponed;
  bool _deciding = false;

  /// Scrolling the banner away must not forget "Decide later".
  @override
  bool get wantKeepAlive => true;

  Future<void> _decide(SongNotes shown, {required bool keepMine}) async {
    if (_deciding) return;
    _deciding = true;
    final scores = ref.read(scoreRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    final l10n = _l10n(context);
    try {
      final failure = (await scores.resolveConflict(
        widget.song.id,
        keepMine: keepMine,
        shown: shown,
      )).getLeft().toNullable();
      if (failure == null || !mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            failure.errorCode == BackendErrorCode.notesChanged
                ? l10n.notesChangedAgain
                : backendErrorMessage(l10n, failure),
          ),
        ),
      );
    } finally {
      _deciding = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final notes = ref.watch(songNotesProvider(widget.song.id)).value;
    if (notes == null) return const SizedBox.shrink();
    final l10n = _l10n(context);
    final stored = notes.stored;
    final cloud = notes.cloud;

    if (widget.canEdit && cloud != null && cloud.revision != _postponed) {
      final format = DateFormat.yMMMd(AppLocalizations.of(context)?.localeName)
          .add_jm();
      String date(DateTime at) => format.format(at.toLocal());
      const minTarget = Size(44, 44);
      return _NoticeCard(
        key: const ValueKey('notes_conflict_banner'),
        icon: Icons.cloud_sync_outlined,
        text: stored == null
            ? l10n.notesConflictBanner(date(cloud.editedAt))
            : l10n.notesConflictBoth(
                date(
                  DateTime.fromMillisecondsSinceEpoch(
                    stored.revision.editedAtMs,
                  ),
                ),
                date(cloud.editedAt),
              ),
        actions: [
          if (stored != null)
            OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: minTarget),
              onPressed: () => _decide(notes, keepMine: true),
              child: Text(l10n.notesKeepDevice),
            ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: minTarget),
            onPressed: () => _decide(notes, keepMine: false),
            // With no notes here, there is no other copy to delete.
            child: Text(
              stored == null ? l10n.notesUseCloudOnly : l10n.notesUseCloud,
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: minTarget,
              foregroundColor: BattutaBrand.of(context).ink,
            ),
            onPressed: () => setState(() => _postponed = cloud.revision),
            child: Text(l10n.notesDecideLater),
          ),
        ],
      );
    }
    if (notes.mismatch) {
      return _NoticeCard(
        key: const ValueKey('notes_mismatch_banner'),
        icon: Icons.music_off_outlined,
        text: l10n.notesMismatchBanner,
      );
    }
    return const SizedBox.shrink();
  }
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({
    required this.icon,
    required this.text,
    this.actions = const [],
    super.key,
  });

  final IconData icon;
  final String text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final brand = BattutaBrand.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: brand.card,
        borderRadius: BattutaRadius.smAll,
        border: Border.all(color: brand.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: brand.accentInk),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: brand.ink),
                ),
              ),
            ],
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ],
      ),
    );
  }
}
